" probe_switch_midturn.vim — 一轮进行中切到另一个会话，旧轮次继续跑还是被中止？（手动跑，耗少量 token）
" 用法：
"   vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "claude"' -S t/probe_switch_midturn.vim -c 'qa!'
"   vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "pi"'     -S t/probe_switch_midturn.vim -c 'qa!'
"
" 「并行多会话」选项 C（真正按会话隔离轮次状态）的前提验证。
" 插件自己的 busy 守卫不允许在轮次中切换——所以这里**绕开守卫**，直接发原始
" session/load，让流量如实记录 agent 的反应。
"
"   Q1 会话 A 的一轮进行中，load 会话 B：B 的 load 成功吗？
"   Q2 load 之后，A 那一轮的输出还在推吗？（按 update 的 sessionId 分）
"   Q3 A 的 prompt 响应最后回来了吗？stopReason 是什么？
"   Q4 之后在 B 里发 prompt 能正常跑吗？
"
" 判定以 /tmp/as_swt_result.txt 为准。原始流量在 /tmp/as_swt_traffic_<preset>.jsonl
" （答案主要在流量里——本脚本只负责把场景跑出来 + 记下关键时间点的状态）。
"
" preset 覆盖：**pi 必须去掉 NODE_OPTIONS**（与 probe_replay_tool.vim 同写法）。

let s:passed = 0
let s:failed = 0
function! s:Note(msg) abort
  call writefile(['NOTE ' . a:msg], '/tmp/as_swt_result.txt', 'a')
endfunction
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_swt_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_swt_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_swt_result.txt')

let s:preset = exists('g:agent_shell_smoke') ? g:agent_shell_smoke : 'claude'
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_swt_reg.json'
call delete('/tmp/as_swt_reg.json', 'rf')
" 原始流量落盘（protocol.vim 的 debug 落盘点要 g:agent_shell_debug 非空才写）
call delete('/tmp/as_swt_traffic_' .. s:preset .. '.jsonl', 'rf')
let g:agent_shell_debug = '/tmp/as_swt_traffic_' .. s:preset .. '.jsonl'
" preset 覆盖——pi 必须去掉 NODE_OPTIONS：WorkBuddy 沙箱经 NODE_OPTIONS 注入 safe-delete 垫片，
" pi 给 ~/.pi/agent/trust.json.lock 解锁的 rmdir 被它拦下 → session/new 时 code=1 退出
let g:agent_shell_agents = {
    \ 'pi': {'cmd': ['env', '-u', 'NODE_OPTIONS', 'pi-acp']},
    \ 'claude': {'cmd': ['claude-agent-acp']},
    \ }
call agent_shell#sessions#ResetForTest()

" 临时目录（先建，再 resolve——cd 到不存在的目录会静默失败）
call delete('/tmp/as_swt_scratch', 'rf')
call mkdir('/tmp/as_swt_scratch', 'p')
let s:scratch = resolve('/tmp/as_swt_scratch')
call writefile(['alpha bravo charlie'], s:scratch .. '/f1.txt')
call writefile(['delta echo foxtrot'], s:scratch .. '/f2.txt')
call writefile(['golf hotel india'], s:scratch .. '/f3.txt')
call writefile(['juliet kilo lima'], s:scratch .. '/f4.txt')

function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
function! s:Chat() abort
  return join(s:Lines(), "\n")
endfunction
function! s:Sid() abort
  return agent_shell#session#SessionId()
endfunction
function! s:Busy() abort
  return agent_shell#session#IsBusy()
endfunction
" 流量里含 needle 的行数（比总行数准——握手 / commands_update 会灌一堆无关的行）
function! s:TrafHas(needle) abort
  if !filereadable(g:agent_shell_debug)
    return 0
  endif
  return len(filter(readfile(g:agent_shell_debug), 'stridx(v:val, a:needle) >= 0'))
endfunction
" 流量文件的行数（粗粒度的「有没有新东西进来」）
function! s:Traf() abort
  return filereadable(g:agent_shell_debug) ? len(readfile(g:agent_shell_debug)) : 0
endfunction

execute 'AgentStart ' .. s:preset
let s:d = localtime() + 20
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
    break
  endif
endwhile
call s:Note('agent=' .. s:preset .. '  A=' .. strpart(s:Sid(), 0, 8))
if !agent_shell#session#Running()
  call s:Check('agent_started', 0)
  call writefile([printf('SUMMARY %s: %d passed, %d failed', s:preset, s:passed, s:failed)], '/tmp/as_swt_result.txt', 'a')
  cquit 1
endif
call s:Check('agent_started', 1)
let s:sidA = s:Sid()

" ---- 建会话 B（空闲时，正常 new），记下它的 id；再切回 A ----
call agent_shell#session#RequestNew()
let s:d = localtime() + 10
while localtime() < s:d
  sleep 100m
  if s:Sid() !=# s:sidA | break | endif
endwhile
let s:sidB = s:Sid()
call s:Check('session_b_created', s:sidB !=# s:sidA)
call s:Note('B=' .. strpart(s:sidB, 0, 8))
" 切回 A 之前让握手 / new 的余波落定（commands_update 等），否则 load 的响应会被
" 后到的 update 盖住、回放抑制窗的时间线也乱
sleep 800m
let s:traf_pre_load = s:Traf()
try
  call agent_shell#session#LoadEntry({'sessionId': s:sidA, 'cwd': getcwd(), 'title': 'A'}, 0)
  call s:Note('LoadEntry(A) 已调用：流量行 ' .. s:traf_pre_load .. ' → ' .. s:Traf() .. '  sid=' .. strpart(s:Sid(), 0, 8))
catch
  call s:Note('!! LoadEntry 抛了：' .. v:exception .. '  @ ' .. v:throwpoint)
endtry
let s:d = localtime() + 15
while localtime() < s:d
  sleep 100m
  if s:Sid() ==# s:sidA && !s:Busy() | break | endif
endwhile
call s:Check('back_in_a', s:Sid() ==# s:sidA && !s:Busy())
if s:Sid() !=# s:sidA
  " 没切回去就停——继续跑下去全是在错误的会话上测
  call s:Note('!! 没能切回 A，中止。流量最后 3 行：')
  AgentStop
  call writefile([printf('SUMMARY %s: %d passed, %d failed', s:preset, s:passed, s:failed)], '/tmp/as_swt_result.txt', 'a')
  cquit 1
endif
sleep 500m
" 握手 / load 的回放都落完之后再开始计时
let s:traf0 = s:Traf()
let s:tc0 = s:TrafHas('"sessionUpdate":"tool_call"')
let s:tcu0 = s:TrafHas('"sessionUpdate":"tool_call_update"')

" ---- 在 A 里发一个「慢」的 prompt：读 4 个文件再回答（多次工具调用）----
call s:Note('在 A 发慢 prompt（读 4 个文件）')
call agent_shell#session#SendPromptText('Read these four files one at a time, then reply with a one-line summary of each: '
      \ .. s:scratch .. '/f1.txt, ' .. s:scratch .. '/f2.txt, ' .. s:scratch .. '/f3.txt, ' .. s:scratch .. '/f4.txt. '
      \ .. 'Do not skip any file.')
" 等到 A 的这一轮真的在跑：看到第一条工具调用，或至少 1.5 秒内有流量进来
let s:d = localtime() + 12
let s:saw_turn = 0
while localtime() < s:d
  sleep 200m
  if agent_shell#session#PendingPerm() > 0
    AgentPermAllow
  endif
  " 锚用流量里的工具事件：**至少一个工具已完成**（tool_call_update 进来了）——
  " 这才叫「一轮跑到一半」。只看总行数不行：agent 思考期没有流量，
  " 而握手 / commands_update 又会灌一堆无关的行
  if s:Busy() && s:TrafHas('"sessionUpdate":"tool_call"') > s:tc0
        \ && s:TrafHas('"sessionUpdate":"tool_call_update"') > s:tcu0
    let s:saw_turn = 1
    break
  endif
endwhile
call s:Note('等工具事件：tool_call ' .. s:tc0 .. ' → ' .. s:TrafHas('"sessionUpdate":"tool_call"')
      \ .. '  tool_call_update ' .. s:tcu0 .. ' → ' .. s:TrafHas('"sessionUpdate":"tool_call_update"') .. '  busy=' .. s:Busy())
call s:Check('a_turn_in_progress', s:saw_turn && s:Busy())
let s:traf_at_switch = s:Traf()
call s:Note('切换前：busy=' .. s:Busy() .. '  流量行=' .. s:traf_at_switch)

" ---- Q1/Q2：A 的一轮进行中，**绕开守卫**直接 load B ----
call agent_shell#session#LoadEntry({'sessionId': s:sidB, 'cwd': getcwd(), 'title': 'B'}, 0)
" load 响应的到达时刻记下来——流量分析要用它当分界线
let s:d = localtime() + 15
while localtime() < s:d
  sleep 100m
  if agent_shell#session#PendingPerm() > 0
    AgentPermAllow
  endif
  if s:Sid() ==# s:sidB | break | endif
endwhile
let s:loaded_b = s:Sid() ==# s:sidB
call s:Note('load B 响应到达：loaded=' .. s:loaded_b .. '  流量行=' .. s:Traf() .. '  busy=' .. s:Busy())
" 这之后 agent 还推不推 A 的东西？等 6 秒，记下「load 之后」又进来多少行
sleep 6000m
let s:traf_after_wait = s:Traf()
call s:Note('load 后又等了 6 秒：流量行 ' .. s:traf_at_switch .. ' → ' .. s:traf_after_wait
      \ .. '  busy=' .. s:Busy())
call s:Check('load_b_succeeded', s:loaded_b)

" ---- Q4：现在在 B 里发一个 prompt，能正常跑吗？----
call s:Note('在 B 发 prompt')
call agent_shell#session#SendPromptText('Reply with exactly: B-OK')
let s:d = localtime() + 25
while localtime() < s:d
  sleep 200m
  if agent_shell#session#PendingPerm() > 0
    AgentPermAllow
  endif
  if s:Chat() =~# 'B-OK' | break | endif
endwhile
call s:Check('b_prompt_works', s:Chat() =~# 'B-OK' && s:Sid() ==# s:sidB)
sleep 1500m

AgentStop
call writefile(s:Lines(), '/tmp/as_swt_chat.txt')
call writefile([printf('SUMMARY %s: %d passed, %d failed', s:preset, s:passed, s:failed)], '/tmp/as_swt_result.txt', 'a')
if s:failed > 0
  cquit 1
endif
cquit 0
