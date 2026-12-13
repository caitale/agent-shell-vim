" probe_real_load.vim — 真实 agent 的 session/load 契约探针（手动跑，消耗少量 token）
" 用法：
"   vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "claude"' -S t/probe_real_load.vim -c 'qa!'
"   vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "pi"'     -S t/probe_real_load.vim -c 'qa!'
"
" 「切换会话不丢轮次」设计前的事实核对（2026-12-12）。此前 load 的真实响应形状
" 从未实测（M3 降级声明在案），仓库里也没有 load 的真实流量样本。
"
"   Q1 session/load 成功响应是什么形状？（sessionId / modes / configOptions）
"      —— 只能从落盘的原始 JSON 看，本脚本只负责把流量录下来
"   Q2 同一进程里握手 → 对话 → load 回同一个会话，能否成功？
"   Q3 load 之后 agent 还记得之前的对话内容吗？（会话内容真的恢复）
"   Q4 轮次进行中 load 另一个会话：agent 接受还是报错？旧轮次的输出还会推来吗？
"
" 判定以 /tmp/agent_shell_probe_load_result.txt 为准（vim -es 退出码不可靠）。
" 直接调 session#LoadEntry()（收 sessionId）——:AgentSessionLoad 的参数是登记表序号，
" 在探针里绕一层没有意义。

let s:passed = 0
let s:failed = 0
function! s:Note(msg) abort
  call writefile(['NOTE ' . a:msg], '/tmp/agent_shell_probe_load_result.txt', 'a')
endfunction
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/agent_shell_probe_load_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/agent_shell_probe_load_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/agent_shell_probe_load_result.txt')

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction
function! s:Turns() abort
  return len(split(s:Chat(), 'stopReason=')) - 1
endfunction
function! s:WaitTurns(want, timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 300m
    " mock 每轮都挂在权限请求上；探针里顺手拒绝，让干跑能走通。
    " 真实 agent 的简单问答不需要授权，这条对真机是空操作
    if agent_shell#session#PendingPerm() > 0
      AgentPermReject
    endif
    if s:Turns() >= a:want
      return 1
    endif
  endwhile
  return 0
endfunction
" 等 load 的结果行出现——**只在基线行数之后的新增区段里找**。
" 不能用全文文本锚：第一次 load 留下的「已恢复会话」还在 buffer 里，第二次 load
" 的 WaitLoad 会秒回（命中上一轮的残留），断言在响应到达前就执行了。
" 实测踩坑（2026-12-13）：第三次撞上「文本锚命中残留」。
" 基线 = **分隔线的行号**（= 当时历史区的末尾）。
" 不能用 buffer 总行数当基线：新内容是 appendbufline 在分隔线**之前**插入的，
" 分隔线随之下移——「已恢复会话」的行号 ≤ 总行数基线，落在「之后的新增区段」之外，
" WaitLoad 永远等不到（实测踩坑，2026-12-13）。Since() 取的也是「基线行之后、分隔线之前」。
function! s:Base() abort
  return index(getbufline(bufnr('agent-shell-chat'), 1, '$'), '── input ──')
endfunction
" 基线位置（含）到分隔线（不含）的历史区——即这次操作新增的行
function! s:Since(base) abort
  let l:lines = getbufline(bufnr('agent-shell-chat'), 1, '$')
  let l:sep = index(l:lines, '── input ──')
  if l:sep < 0
    return []
  endif
  " base 是 0-based 的分隔线索引。新行恰好插在 base 这个位置（原分隔线处），
  " 分隔线移到 base+n——所以新增区段是 lines[base : sep-1]，**从 base 开始**（不是 base+1）
  return l:lines[a:base : l:sep - 1]
endfunction
" 等 load 的结果行——只在 Since(base) 里找。不能用全文文本锚（会命中上一轮残留）
function! s:WaitLoad(base, timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 200m
    " 注意正则里的 \\|：filter() 的表达式是双引号 Vim 字符串，未知转义 \| 会被吃成
    " 字面 |（正则里是竖线，不是「或」）——必须写 \\|。（实测踩坑，2026-12-13：
    " 明明 seg 首行就是「已恢复会话」，hit 恒为 0）
    if len(filter(copy(s:Since(a:base)), 'v:val =~# "已恢复会话\\|session/load 失败"')) > 0
      return 1
    endif
  endwhile
  return 0
endfunction
" 全 buffer 的行
function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
" 某个「[AI] 开头的行」里含 needle 的条数。
" **不能用 s:Chat() =~# '\[AI\].*X'**：对 join(…, "\n") 得到的字符串，Vim 的 `.` 会跨
" 换行——那个正则的真实含义是「某个 [AI] 之后（隔多少行都算）出现过 X」。
" 实测踩坑（2026-12-13）：\[AI\].*ALPHA-ONE 命中了「[AI] …（思考中）^@[AI] ALPHA-ONE」
function! s:AiCount(needle, lines) abort
  return len(filter(copy(a:lines), 'v:val =~# "^\\[AI\\]" && stridx(v:val, a:needle) >= 0'))
endfunction
" 基线之后出现的结果行里有没有「已恢复会话」
function! s:LoadedOk(base) abort
  return len(filter(copy(s:Since(a:base)), 'v:val =~# "^\\[SESS\\] 已恢复会话"')) == 1
endfunction

let s:preset = exists('g:agent_shell_smoke') ? g:agent_shell_smoke : 'claude'
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_agents = {
    \ 'pi': {'cmd': ['env', '-u', 'NODE_OPTIONS', 'pi-acp']},
    \ 'claude': {'cmd': ['claude-agent-acp']},
    \ }
let g:agent_shell_registry_path = '/tmp/agent_shell_probe_load_reg.json'
" 原始流量落盘——Q1 的响应形状只能从原始 JSON 看
" 落盘文件名带 preset——claude / pi 各跑一次时不会互相覆盖（2026-12-12 踩过：
" 后跑的把先跑的原始流量覆盖了，想回头核对时已拿不到）
let g:agent_shell_debug = '/tmp/agent_shell_probe_load_' .. s:preset .. '.jsonl'

execute 'AgentStart ' .. s:preset
let s:d = localtime() + 90
while localtime() < s:d
  sleep 200m
  if s:Chat() =~# 'session 建立成功'
    break
  endif
endwhile
if s:Chat() !~# 'session 建立成功'
  call s:Note('handshake failed: ' . strpart(s:Chat(), 0, 300))
  AgentStop
  cquit 1
endif
let s:sid1 = agent_shell#session#SessionId()
call s:Note('S1(握手得到)=' .. s:sid1)

" ---- 会话 1：留一句可验证的记忆 ----
AgentSend Remember the codeword ALPHA-ONE. Reply with exactly: ok
call s:Check('s1_turn_done', s:WaitTurns(1, 120))

" ---- 建会话 2（同进程 session/new）----
call agent_shell#session#RequestNew()
sleep 3000m
let s:sid2 = agent_shell#session#SessionId()
call s:Note('S2(session/new 之后)=' .. s:sid2)
call s:Check('new_changes_sid', s:sid2 !=# s:sid1)
AgentSend Reply with exactly the word: pong
call s:Check('s2_turn_done', s:WaitTurns(2, 120))
" 会话 2 不该知道会话 1 的暗号
" 会话 2 不该知道会话 1 的暗号：到此刻为止，任何 [AI] 行里都不该有 ALPHA-ONE
" （只在 [AI] 开头的行里找——见 AiCount 的说明，跨行正则会误命中）
call s:Check('s2_does_not_know_codeword', s:AiCount('ALPHA-ONE', s:Lines()) == 0)

" ---- Q2 / Q3：load 回会话 1 ----
" 记下 load 之前的行数：之后的新增区段从这之后算
let s:n_before_load = s:Base()
call agent_shell#session#LoadEntry({'sessionId': s:sid1, 'cwd': getcwd(), 'title': 'probe-s1'}, 0)
call s:Check('load_s1_accepted', s:WaitLoad(s:n_before_load, 40) && s:LoadedOk(s:n_before_load))
let s:sid3 = agent_shell#session#SessionId()
call s:Note('S3(load 之后)=' .. s:sid3 .. '  与 S1 ' .. (s:sid3 ==# s:sid1 ? '相同' : '不同'))
" ① 修复后的核心断言：pi 的响应不带 sessionId，客户端要回退到请求里的 id
call s:Check('load_updates_sid', s:sid3 ==# s:sid1)
call s:Check('load_no_missing_id_warning', s:Chat() !~# 'load 响应缺 sessionId')
" ③ 回放不呈现：load 之后的聊天里，会话 1 的历史（会话 1 里说过的话）不再出现
let s:lines_after = s:Since(s:n_before_load)
call s:Check('load_replay_not_rendered',
      \ len(filter(copy(s:lines_after), 'v:val =~# "Remember the codeword"')) == 0
      \ && len(filter(copy(s:lines_after), 'v:val =~# "^\[AI\] ok$"')) == 0)
call s:Check('load_window_closed', !agent_shell#session#IsSuppressingReplay())
AgentSend What codeword did I ask you to remember? Reply with only the codeword.
call s:Check('s3_turn_done', s:WaitTurns(3, 120))
" 只看 load 之后新增的区段、只在 [AI] 开头的行里找（见 AiCount）
call s:Check('load_restores_context', s:AiCount('ALPHA-ONE', s:Since(s:n_before_load)) >= 1)

" ---- ③/④ 切换后的结构：分隔线完好、无回放 ----
" 切到会话 2（它有一段历史：pong 一轮），回放不该显示，分隔线不该被破坏
let s:n_before_load2 = s:Base()
call agent_shell#session#LoadEntry({'sessionId': s:sid2, 'cwd': getcwd(), 'title': 'probe-s2'}, 0)
call s:Check('load_s2_accepted', s:WaitLoad(s:n_before_load2, 40) && s:LoadedOk(s:n_before_load2))
call s:Check('load_s2_updates_sid', agent_shell#session#SessionId() ==# s:sid2)
let s:lines2 = getbufline(bufnr('agent-shell-chat'), 1, '$')
let s:after2 = s:Since(s:n_before_load2)
call s:Check('switch_replay_not_rendered',
      \ len(filter(copy(s:after2), 'v:val =~# "Reply with exactly the word: pong"')) == 0
      \ && len(filter(copy(s:after2), 'v:val =~# "codeword"')) == 0)
call s:Check('switch_sep_intact',
      \ len(filter(copy(s:lines2), 'v:val ==# "── input ──"')) == 1
      \ && len(filter(copy(s:lines2), 'stridx(v:val, "── input ──") >= 0 && v:val !=# "── input ──"')) == 0)
" 切换之后正常对话（基线取 load 完成之后——否则会数到 load 之前的旧输出）
let s:n_after_load2 = s:Base()
AgentSend Reply with exactly the word: pong
" 轮次计数：暗号(1) + 会话2的pong(2) + 问暗号(3) + 切换后的pong(4)——是第 4 轮
call s:Check('after_switch_turn_works', s:WaitTurns(4, s:preset ==# 'mock' ? 8 : 150))
let s:t2 = s:Since(s:n_after_load2)
call s:Check('after_switch_echo', len(filter(copy(s:t2), 'v:val ==# "[你] Reply with exactly the word: pong"')) == 1)
call s:Check('after_switch_pong', len(filter(copy(s:t2), 'v:val =~# "^\\[AI\\].*pong"')) >= 1)

" ---- busy 守卫：轮次进行中走命令层切换，应被拦住 ----
" 走用户的真实入口（:AgentSessionLoad），不绕过守卫直调 LoadEntry——
" 上一版探针直调底层，测到的「轮次进行中 load → 旧输出串入」真实用户遇不到
AgentSend Write a 300-word story about a river. Do not use any tools.
sleep 1500m
let s:sid_before_guard = agent_shell#session#SessionId()
AgentSessionLoad
sleep 800m
call s:Check('busy_guard_blocks_switch',
      \ agent_shell#session#IsBusy()
      \ && agent_shell#session#SessionId() ==# s:sid_before_guard
      \ && s:Chat() =~# '轮次进行中')
" mock 上两次 load 都失败，轮次计数对不上——短超时让干跑快点结束（真机不受影响）
call s:WaitTurns(5, s:preset ==# 'mock' ? 8 : 150)  " river 故事是第 5 轮

AgentStop
call writefile(split(s:Chat(), "\n"), '/tmp/agent_shell_probe_load_chat.txt')
call writefile([printf('SUMMARY %s: %d passed, %d failed', s:preset, s:passed, s:failed)], '/tmp/agent_shell_probe_load_result.txt', 'a')
if s:failed > 0
  cquit 1
endif
qa!
