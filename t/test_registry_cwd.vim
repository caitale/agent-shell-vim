" test_registry_cwd.vim — 登记表按工作目录隔离（isolate-registry-by-cwd）
" 根因：登记表「进程内读一次 + 整份覆盖」→ 多个 Vim 并用时后写的抹掉先写的。
" 现在无内存副本：唯一的写入口 WriteRegistry(Mutate) 读盘 → 变换 → 写回；
" 读也直接读盘。本文件在**单进程**里覆盖并发矩阵——「另一个 Vim 写了」用直接
" writefile 模拟（文件系统层面等价，零抖动）。双进程 E2E 在 test_registry_concurrent.vim。
"
" 三个夹具教训（都是 2026-12-13 写这个文件时踩的）：
"   ① 目录要先 mkdir——resolve() 对不存在的路径不报错，cd 却会静默失败
"   ② macOS 的 /tmp 是 /private/tmp 的链接：手工写 cwd 用 resolve() 或 getcwd()
"   ③ 取「新增区段」的基线用分隔线行号，不用 buffer 总行数
" 用法：vim -Nu NONE -n -es -S t/test_registry_cwd.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_regcwd_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_regcwd_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_regcwd_result.txt')

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'

" ---- 夹具目录：先建，再 resolve ----
let s:base = '/tmp/as_regcwd'
call delete(s:base, 'rf')
let s:dirX = resolve(s:base .. '/X')
let s:dirY = resolve(s:base .. '/Y')
let s:dirZ = resolve(s:base .. '/Z')
call mkdir(s:dirX, 'p')
call mkdir(s:dirY, 'p')
call mkdir(s:dirZ, 'p')
let s:dirX = resolve(s:base .. '/X')
let s:dirY = resolve(s:base .. '/Y')
let s:dirZ = resolve(s:base .. '/Z')
let s:reg = s:base .. '/reg.json'
let g:agent_shell_registry_path = s:reg

function! s:Disk() abort
  if !filereadable(s:reg)
    return []
  endif
  return json_decode(readfile(s:reg)[0])
endfunction
" 文件里 sessionId == id 的条数
function! s:Count(id) abort
  return len(filter(copy(s:Disk()), 'v:val.sessionId ==# a:id'))
endfunction
function! s:Find(id) abort
  for e in s:Disk()
    if e.sessionId ==# a:id
      return e
    endif
  endfor
  return {}
endfunction
" 文件里 cwd == key 的条数
function! s:InBucket(key) abort
  return len(filter(copy(s:Disk()), 'get(v:val, "cwd", "") ==# a:key'))
endfunction
" 手工写一份登记表（模拟磁盘上的既有状态 / 另一个 Vim 写的）
function! s:Seed(entries) abort
  call writefile([json_encode(a:entries)], s:reg)
endfunction
function! s:E(id, cwd) abort
  return {'preset': 'mock', 'sessionId': a:id, 'title': a:id, 'cwd': a:cwd, 'lastUsed': '2026-12-13T00:00:00'}
endfunction
function! s:Clear() abort
  call delete(s:reg, 'rf')
  call agent_shell#sessions#ResetForTest()
endfunction
function! s:Go(dir) abort
  execute 'cd ' .. fnameescape(a:dir)
endfunction
" 当前目录可见的条目里 sessionId == id 的条数
function! s:VisibleCount(id) abort
  return len(filter(copy(agent_shell#sessions#Registry()), 'v:val.sessionId ==# a:id'))
endfunction
" 从缓冲区末尾起「含 needle 的新增行」——基线用分隔线行号
function! s:NewHits(base, needle) abort
  let l:lines = getbufline(bufnr('agent-shell-chat'), 1, '$')
  let l:sep = index(l:lines, '── input ──')
  if l:sep < 0
    return 0
  endif
  return len(filter(copy(l:lines[a:base : l:sep - 1]), 'stridx(v:val, a:needle) >= 0'))
endfunction
function! s:Base() abort
  if !bufexists('agent-shell-chat')
    return 0
  endif
  return index(getbufline(bufnr('agent-shell-chat'), 1, '$'), '── input ──')
endfunction

call s:Clear()
call s:Go(s:dirX)

" ---- CwdKey 的规范化（经 Register 后读回的 cwd 间接测）----
call s:Clear()
call agent_shell#sessions#Register('mock', 'k1', 'k1', s:dirX .. '/')
call agent_shell#sessions#Register('mock', 'k2', 'k2', s:dirX)
call agent_shell#sessions#Register('mock', 'k3', 'k3', '/')
call agent_shell#sessions#Register('mock', 'k4', 'k4', '')
call agent_shell#sessions#Register('mock', 'k5', 'k5', v:null)
call s:Check('cwdkey_normalizes',
      \ s:Find('k1').cwd ==# s:dirX
      \ && s:Find('k2').cwd ==# s:dirX
      \ && s:Find('k3').cwd ==# '/'
      \ && s:Find('k4').cwd ==# ''
      \ && s:Find('k5').cwd ==# ''
      \ && len(s:Disk()) == 5)

" ---- Latest()：本目录优先于别的目录 ----
call s:Clear()
" Y 的条目写在最前（磁盘上「更近」），X 的在后
call s:Seed([s:E('y1', s:dirY), s:E('x1', s:dirX)])
call s:Go(s:dirX)
call s:Check('registry_latest_prefers_own_cwd', agent_shell#sessions#Latest().sessionId ==# 'x1')

" ---- Latest()：本目录没有 → 回退公共区 ----
call s:Clear()
call s:Seed([s:E('y1', s:dirY), s:E('sh1', '')])
call s:Check('registry_latest_falls_back_to_shared', agent_shell#sessions#Latest().sessionId ==# 'sh1')

" ---- Latest()：公共区排在本目录前面时，仍取本目录的（钉住评审 B2）----
call s:Clear()
call s:Seed([s:E('sh1', ''), s:E('x1', s:dirX)])
call s:Check('registry_latest_shared_not_ahead_of_own',
      \ agent_shell#sessions#Latest().sessionId ==# 'x1'
      \ && map(copy(agent_shell#sessions#Registry()), 'v:val.sessionId') ==# ['x1', 'sh1'])

" ---- 写时保留别的目录 ----
call s:Clear()
call s:Seed([s:E('y1', s:dirY), s:E('sh1', '')])
call agent_shell#sessions#Register('mock', 'x1', 'x1', s:dirX)
call s:Check('registry_save_keeps_other_dirs', s:Count('y1') == 1 && s:Find('y1').cwd ==# s:dirY)
call s:Check('registry_save_keeps_shared', s:Count('sh1') == 1 && s:Find('sh1').cwd ==# '')

" ---- cap 按目录算 ----
call s:Clear()
call s:Seed([s:E('y1', s:dirY)])
for i in range(25)
  call agent_shell#sessions#Register('mock', 'x' .. i, 'x' .. i, s:dirX)
endfor
" 最新的留着、最旧的被裁（注释写在这里——续行内写 " 注释会吞掉整条断言，E116）
call s:Check('registry_cap_per_cwd',
      \ s:InBucket(s:dirX) == 20
      \ && s:InBucket(s:dirY) == 1
      \ && s:Count('x24') == 1
      \ && s:Count('x0') == 0)

" ---- 跨目录登记落在它自己的桶里（钉住评审 B1）----
call s:Clear()
call agent_shell#sessions#Register('mock', 'x1', 'x1', s:dirX)
" 在 X 的 Vim 里恢复 Y 的会话 → Register(…, cwd=Y)
call agent_shell#sessions#Register('mock', 'y1', 'y1', s:dirY)
call s:Check('registry_cross_cwd_register_lands_in_its_bucket',
      \ s:Find('y1').cwd ==# s:dirY
      \ && s:InBucket(s:dirX) == 1
      \ && s:InBucket(s:dirY) == 1)

" ---- 公共区的条目被重新登记到目录后迁移（一次写里完成）----
call s:Clear()
call s:Seed([s:E('s9', ''), s:E('y1', s:dirY)])
call agent_shell#sessions#Register('mock', 's9', 's9', s:dirX)
call s:Check('registry_shared_migrates_on_reregister',
      \ s:Count('s9') == 1
      \ && s:Find('s9').cwd ==# s:dirX
      \ && s:InBucket('') == 0)

" ---- 旧格式：条目没有 cwd 键 → 公共区 ----
call s:Clear()
call writefile([json_encode([{'preset': 'mock', 'sessionId': 'old1', 'title': 't'}])], s:reg)
call s:Check('registry_legacy_no_cwd_field',
      \ agent_shell#sessions#Latest().sessionId ==# 'old1'
      \ && s:Count('old1') == 1)
" 另一个目录登记后，旧条目原样在（没被抹掉，也没被改写）
call agent_shell#sessions#Register('mock', 'x1', 'x1', s:dirX)
call s:Check('registry_legacy_kept_intact',
      \ !has_key(s:Find('old1'), 'cwd')
      \ && s:Count('old1') == 1)

" ---- 每次都读盘：外部写了之后能读到（钉住突变①——恢复缓存时这条红）----
call s:Clear()
call agent_shell#sessions#Register('mock', 'x1', 'x1', s:dirX)
" 模拟另一个 Vim 写了
call s:Seed([s:E('ext1', s:dirX), s:E('x1', s:dirX)])
call s:Check('registry_rereads_each_time',
      \ s:VisibleCount('ext1') == 1
      \ && agent_shell#sessions#Latest().sessionId ==# 'ext1')
" 本进程再写，外部写的那条还在（读-改-写，不是整份覆盖）
call agent_shell#sessions#Register('mock', 'x2', 'x2', s:dirX)
call s:Check('registry_external_write_survives', s:Count('ext1') == 1 && s:Count('x2') == 1)

" ---- RemoveEntry：只删它该删的 ----
call s:Clear()
call s:Seed([s:E('y1', s:dirY), s:E('x1', s:dirX), s:E('sh1', '')])
call agent_shell#sessions#RemoveEntry('x1')
call s:Check('registry_remove_scoped', s:Count('x1') == 0 && s:Count('y1') == 1 && s:Count('sh1') == 1)
" 删一个不存在的 → 文件不动（有变化才写）
let s:before = readfile(s:reg)
call agent_shell#sessions#RemoveEntry('nope')
call s:Check('registry_remove_noop_keeps_file', readfile(s:reg) ==# s:before)

" ---- 空提示的两种情况 ----
call s:Clear()
call agent_shell#render#Open('bottom')
" ① 文件不存在：登记表为空
let s:b = s:Base()
AgentSessionLoad
call s:Check('registry_empty_vs_other_cwd_hint_empty',
      \ s:NewHits(s:b, '登记表为空') == 1
      \ && s:NewHits(s:b, '当前目录没有登记的会话') == 0)
" ② 只有别的目录的条目：说清楚是「当前目录没有」
call s:Seed([s:E('y1', s:dirY)])
let s:b = s:Base()
AgentSessionLoad
call s:Check('registry_empty_vs_other_cwd_hint_other',
      \ s:NewHits(s:b, '当前目录没有登记的会话') == 1
      \ && s:NewHits(s:b, '登记表为空') == 0)

" ---- 损坏文件：只警告一次、文件保持原样 ----
call s:Clear()
call writefile(['{corrupted'], s:reg)
call agent_shell#sessions#ResetForTest()
call agent_shell#render#Open('bottom')
let s:b = s:Base()
AgentSessionLoad
call agent_shell#sessions#Latest()
call agent_shell#sessions#Registry()
call s:Check('registry_corrupt_warned_once',
      \ s:NewHits(s:b, '登记表读取失败') == 1
      \ && readfile(s:reg) ==# ['{corrupted'])
" 修好之后再次损坏 → 会重新警告
call s:Seed([s:E('x1', s:dirX)])
call agent_shell#sessions#Latest()
call writefile(['{corrupted again'], s:reg)
let s:b = s:Base()
call agent_shell#sessions#Latest()
call s:Check('registry_corrupt_rewarns_after_fix', s:NewHits(s:b, '登记表读取失败') == 1)

" ---- 非 dict 数组的文件：按损坏处理，不抛 ----
call s:Clear()
call writefile(['[123, "x"]'], s:reg)
call agent_shell#sessions#ResetForTest()
call agent_shell#render#Open('bottom')
let s:b = s:Base()
let s:latest = agent_shell#sessions#Latest()
call s:Check('registry_non_dict_elems_dropped', empty(s:latest))

AgentStop
execute 'cd ' .. fnameescape(s:root)
call delete(s:base, 'rf')
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
