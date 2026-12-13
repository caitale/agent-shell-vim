" test_registry_concurrent.vim — 双 Vim 进程并发写登记表（isolate-registry-by-cwd E2E）
" 单进程的 test_registry_cwd.vim 用 writefile 模拟「另一个 Vim 写了」，覆盖了并发矩阵；
" 本文件用 job_start 真的再起一个 Vim——验证两个进程各持独立状态时互不覆盖。
"
" 评审 W2 的四个坑：
"   ① 用 v:progpath 起子进程（本机同时有 Homebrew 9.2 和系统 9.1，硬写 'vim' 可能不一致）
"   ② -S 传绝对路径（job_start 切到 cwd 之后相对路径找不到脚本）
"   ③ 起子进程之前先 delete 信号文件（两连跑的第二轮会命中上一轮的残留）
"   ④ 子进程登记完就退出，不死等；父进程轮询带超时，超时 job_stop
" 用法：vim -Nu NONE -n -es -S t/test_registry_concurrent.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_regconc_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_regconc_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_regconc_result.txt')

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'

" ---- 夹具 ----
let s:base = '/tmp/as_regconc'
call delete(s:base, 'rf')
call mkdir(s:base .. '/X', 'p')
call mkdir(s:base .. '/Y', 'p')
let s:dirX = resolve(s:base .. '/X')
let s:dirY = resolve(s:base .. '/Y')
let s:reg = s:base .. '/reg.json'
let s:done = s:base .. '/child.done'
let s:child_script = s:root .. '/t/_registry_child.vim'
" ③ 先清信号文件
call delete(s:done, 'rf')
let g:agent_shell_registry_path = s:reg
call agent_shell#sessions#ResetForTest()

function! s:Disk() abort
  if !filereadable(s:reg)
    return []
  endif
  return json_decode(readfile(s:reg)[0])
endfunction
function! s:Count(id) abort
  return len(filter(copy(s:Disk()), 'get(v:val, "sessionId", "") ==# a:id'))
endfunction

" 父进程在目录 X
execute 'cd ' .. fnameescape(s:dirX)

" ---- ① 父进程（X）先登记 ----
call agent_shell#sessions#Register('mock', 'parent-1', 'parent', s:dirX)
call s:Check('concurrent_parent_first_write', s:Count('parent-1') == 1)

" ---- ② 起子进程（目录 Y）——同一个登记表 ----
let $AS_RC_REG = s:reg
let $AS_RC_SID = 'child-1'
let $AS_RC_CWD = s:dirY
let $AS_RC_DONE = s:done
" ①② v:progpath + 绝对路径；in_io: null 不继承父进程的 stdin
let s:job = job_start([v:progpath, '-Nu', 'NONE', '-n', '-es', '-S', s:child_script],
      \ {'cwd': s:dirY, 'in_io': 'null', 'err_io': 'null', 'out_io': 'null'})

" ④ 轮询信号文件，带超时
let s:deadline = localtime() + 15
let s:child_done = 0
while localtime() < s:deadline
  sleep 100m
  if filereadable(s:done)
    let s:child_done = 1
    break
  endif
  if job_status(s:job)[0] ==# 'dead' && !filereadable(s:done)
    " 进程退了却没写信号——再等一小会儿（writefile 可能晚于退出前的一瞬）
    sleep 300m
    let s:child_done = filereadable(s:done)
    break
  endif
endwhile
if !s:child_done
  call job_stop(s:job)
endif
call s:Check('concurrent_child_done', s:child_done == 1)
call s:Check('concurrent_child_registered', s:Count('child-1') == 1)

" ---- ③ bug 的触发点：父进程再写一次 ----
" 旧实现：父进程用的是自己内存里的旧表（只有 parent-1），整份覆盖 → child-1 被抹掉
call agent_shell#sessions#Register('mock', 'parent-2', 'parent', s:dirX)
call s:Check('concurrent_y_survives_x_write',
      \ s:Count('child-1') == 1
      \ && len(filter(copy(s:Disk()), 'get(v:val, "sessionId", "") ==# "child-1" && get(v:val, "cwd", "") ==# s:dirY')) == 1)
call s:Check('concurrent_x_survives',
      \ s:Count('parent-1') == 1 && s:Count('parent-2') == 1)

" ---- ④ 各自的无参恢复取到自己目录的 ----
call s:Check('concurrent_latest_scoped', agent_shell#sessions#Latest().sessionId ==# 'parent-2')

AgentStop
execute 'cd ' .. fnameescape(s:root)
call delete(s:base, 'rf')
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
