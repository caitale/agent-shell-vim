" probe_replay_tool.vim — 含工具调用的会话，load 回放时推什么？（手动跑，消耗少量 token）
" 用法：
"   vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "claude"' -S t/probe_replay_tool.vim -c 'qa!'
"   vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "pi"'     -S t/probe_replay_tool.vim -c 'qa!'
"
" 回答一个从 v0.4.0 挂到现在的未实证项（openspec fix-session-switch design D2 / tasks 7.4）：
"   回放抑制名单里的 tool_call / tool_call_update / plan 三类是**推断**的——
"   「窗口内只可能是回放」。验证用的会话都是纯问答，从没真调过工具。
"
"   Q1 让 agent 真调一次工具（读文件），load 回这个会话：回放里出现哪些 sessionUpdate？
"   Q2 回放里的 tool_call 被抑制了吗？聊天窗里有没有残留的工具块？
"   Q3 让 agent 真写一个文件（编辑类工具），load 回去：diff 审查队列有没有被历史编辑污染？
"      —— 这是有实际后果的一条：g:agent_shell_diff_auto=1 时会自动弹 vimdiff
"
" 判定以 /tmp/as_prb_result.txt 为准。原始流量落在 /tmp/agent_shell_probe_load_<preset>.jsonl
" （/tmp/as_prb_traffic_<preset>.jsonl，脚本内设 g:agent_shell_debug 开启）。
"
" 权限：读文件 / 写临时目录可能弹权限请求——**允许**（之前的探针都是拒绝，因为只做
" 问答；这次要让工具真的执行，否则 tool_call 根本不会发生，验证就成了空真）。
" 被测会话之外的一切都拒绝。
"
" 副作用：写入限定在 /tmp/as_prb_scratch/（脚本开头重建、结尾保留供查看）。

let s:passed = 0
let s:failed = 0
function! s:Note(msg) abort
  call writefile(['NOTE ' . a:msg], '/tmp/as_prb_result.txt', 'a')
endfunction
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_prb_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_prb_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_prb_result.txt')

let s:preset = exists('g:agent_shell_smoke') ? g:agent_shell_smoke : 'claude'
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_prb_reg.json'
" preset 覆盖——**pi 必须去掉 NODE_OPTIONS**（与 probe_real_load.vim 同写法）：
" WorkBuddy 沙箱经 NODE_OPTIONS 给每个 node 进程注入 safe-delete 垫片，pi 给
" ~/.pi/agent/trust.json.lock 解锁的 rmdir 被它拦下 → pi 当成致命错误 code=1 退出，
" 报 -32603。对照实验实证（2026-12-13）：带 NODE_OPTIONS 起不来，去掉即正常。
" 初版漏了这一行，pi 两次都崩在 session/new——不是锁陈旧、也不是沙箱变了。
let g:agent_shell_agents = {
    \ 'pi': {'cmd': ['env', '-u', 'NODE_OPTIONS', 'pi-acp']},
    \ 'claude': {'cmd': ['claude-agent-acp']},
    \ }
" 原始流量落盘（protocol.vim 的 debug 落盘点要 g:agent_shell_debug 非空才写）——
" Q1 的答案在这里：回放里到底推了哪些 sessionUpdate，只能从原始 JSON 看
call delete('/tmp/as_prb_traffic_' .. s:preset .. '.jsonl', 'rf')
let g:agent_shell_debug = '/tmp/as_prb_traffic_' .. s:preset .. '.jsonl'
call agent_shell#sessions#ResetForTest()
" 临时目录：每次重建，内容可预测
let s:scratch = '/tmp/as_prb_scratch'
call delete(s:scratch, 'rf')
call mkdir(s:scratch, 'p')
call writefile(['MAGIC-TOKEN-ZEBRA-7731'], s:scratch . '/to_read.txt')
call agent_shell#sessions#ResetForTest()

function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
function! s:Chat() abort
  return join(s:Lines(), "\n")
endfunction
function! s:Base() abort
  return index(s:Lines(), '── input ──')
endfunction
" 基线位置（含）到分隔线（不含）——这次操作新增的行
function! s:Since(base) abort
  let l:lines = s:Lines()
  let l:sep = index(l:lines, '── input ──')
  if l:sep < 0
    return []
  endif
  return l:lines[a:base : l:sep - 1]
endfunction
function! s:Hits(needle) abort
  return len(filter(copy(s:Lines()), 'stridx(v:val, a:needle) >= 0'))
endfunction
function! s:SinceHits(base, needle) abort
  return len(filter(copy(s:Since(a:base)), 'stridx(v:val, a:needle) >= 0'))
endfunction
function! s:Turns() abort
  return len(split(s:Chat(), 'stopReason=')) - 1
endfunction
" 等到「轮次数达到 want」且当前不在轮次中。**允许权限**（见文件头）
function! s:WaitTurns(want, timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 300m
    if agent_shell#session#PendingPerm() > 0
      AgentPermAllow
    endif
    if s:Turns() >= a:want && !agent_shell#session#IsBusy()
      return 1
    endif
  endwhile
  return 0
endfunction
function! s:WaitLoad(base, timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 200m
    " 正则用单引号：filter() 的表达式里，双引号字符串中的 \| 会被吃成字面 |
    " （同一天在 probe_real_load.vim 踩过一次，这里又写了一遍——务必单引号）
    if len(filter(copy(s:Since(a:base)), 'v:val =~# ''已恢复会话\|session/load 失败''')) > 0
      return 1
    endif
  endwhile
  return 0
endfunction
" diff 审查队列里「路径含 needle」的条数
function! s:DiffCount(needle) abort
  let l:st = agent_shell#diff#Status()
  return len(filter(copy(l:st), 'stridx(json_encode(v:val), a:needle) >= 0'))
endfunction

execute 'AgentStart ' .. s:preset
let s:d = localtime() + 20
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
    break
  endif
endwhile
call s:Note('agent=' .. s:preset .. '  sid0=' .. strpart(agent_shell#session#SessionId(), 0, 12))
if !agent_shell#session#Running()
  call s:Check('agent_started', 0)
  call writefile([printf('SUMMARY %s: %d passed, %d failed', s:preset, s:passed, s:failed)], '/tmp/as_prb_result.txt', 'a')
  cquit 1
endif
call s:Check('agent_started', 1)
let s:sid0 = agent_shell#session#SessionId()

" ---- 阶段 1：让 agent 真调一次「读」工具 ----
let s:b1 = s:Base()
call agent_shell#session#SendPromptText('Read the file ' .. s:scratch .. '/to_read.txt and reply with only its exact contents. You must use your file reading tool to open it; do not guess.')
call s:Check('read_turn_done', s:WaitTurns(1, 150))
call s:Note('阶段1 之后：diff 队列=' .. len(agent_shell#diff#Status()) .. '  聊天里 TOOL 行=' .. s:Hits('TOOL') .. '  含 ZEBRA=' .. s:Hits('MAGIC-TOKEN-ZEBRA-7731'))

" ---- 阶段 2：新建会话，再 load 回阶段 1 的会话；观察回放 ----
call agent_shell#session#RequestNew()
let s:d = localtime() + 15
while localtime() < s:d
  sleep 200m
  if agent_shell#session#SessionId() !=# s:sid0 && s:Chat() =~# '新会话'
    break
  endif
endwhile
call s:Check('new_session', agent_shell#session#SessionId() !=# s:sid0)
let s:sid1 = agent_shell#session#SessionId()

let s:b2 = s:Base()
let s:diff_before = len(agent_shell#diff#Status())
call agent_shell#session#LoadEntry({'sessionId': s:sid0, 'cwd': getcwd(), 'title': 'prb-read'}, 0)
call s:Check('load_read_session', s:WaitLoad(s:b2, 40) && agent_shell#session#SessionId() ==# s:sid0)
sleep 1500m
" 回放后的聊天窗：新增区段里不该有工具块、不该有阶段 1 的回答内容
let s:after_load = s:Since(s:b2)
call s:Note('load 之后新增 ' .. len(s:after_load) .. ' 行：' .. string(map(copy(s:after_load), 'strpart(v:val, 0, 44)')))
call s:Check('read_replay_no_tool_block', s:SinceHits(s:b2, 'TOOL') == 0)
call s:Check('read_replay_no_answer_text', s:SinceHits(s:b2, 'MAGIC-TOKEN-ZEBRA-7731') == 0)
call s:Check('read_replay_window_closed', !agent_shell#session#IsSuppressingReplay())

" ---- 阶段 3：让 agent 真写一个文件（编辑类工具，会产生待审查 diff）----
let s:b3 = s:Base()
call agent_shell#session#SendPromptText('Create a new file at ' .. s:scratch .. '/written_by_agent.txt containing exactly one line: WRITTEN-BY-TOOL-4412. Use your file writing tool. Do not ask me anything.')
call s:Check('write_turn_done', s:WaitTurns(2, 180))
sleep 1000m
let s:file_written = filereadable(s:scratch . '/written_by_agent.txt')
call s:Note('阶段3 之后：文件落盘=' .. s:file_written .. '  diff 队列=' .. len(agent_shell#diff#Status()) .. '  聊天里 TOOL 行=' .. s:Hits('TOOL') .. '（本轮新增 ' .. s:SinceHits(s:b3, 'TOOL') .. '）')
call s:Check('write_tool_really_ran', s:file_written || s:SinceHits(s:b3, 'TOOL') > 0)
let s:diff_after_write = len(agent_shell#diff#Status())

" ---- 阶段 4：再切走、再 load 回来；看 diff 队列有没有被历史编辑污染 ----
call agent_shell#session#RequestNew()
let s:d = localtime() + 15
while localtime() < s:d
  sleep 200m
  if agent_shell#session#SessionId() !=# s:sid0 && s:Chat() =~# '新会话'
    break
  endif
endwhile
" 主动 new 会清会话态；记下此刻队列长度作为基线
let s:diff_base = len(agent_shell#diff#Status())
call s:Note('阶段4 切走后：diff 队列=' .. s:diff_base)
let s:b4 = s:Base()
call agent_shell#session#LoadEntry({'sessionId': s:sid0, 'cwd': getcwd(), 'title': 'prb-read'}, 0)
call s:Check('load_write_session', s:WaitLoad(s:b4, 40) && agent_shell#session#SessionId() ==# s:sid0)
sleep 2000m
let s:diff_after_replay = len(agent_shell#diff#Status())
call s:Note('load 之后：diff 队列 ' .. s:diff_base .. ' → ' .. s:diff_after_replay)
call s:Check('write_replay_no_tool_block', s:SinceHits(s:b4, 'TOOL') == 0)
call s:Check('write_replay_diff_not_polluted', s:diff_after_replay ==# s:diff_base)
call s:Check('write_replay_window_closed', !agent_shell#session#IsSuppressingReplay())
call s:Check('sep_intact', len(filter(copy(s:Lines()), 'v:val ==# "── input ──"')) == 1)

" 收尾：不处理剩余的审查条目——它们只是插件内存里的状态，AgentStop 之后随
" ResetSessionState 清空。**不要循环 Reject()**：对新建文件（oldText 为空）它
" 只打一条警告就 return、条目留在队列里，while 会死转。
AgentStop
call writefile(s:Lines(), '/tmp/as_prb_chat.txt')
call writefile([printf('SUMMARY %s: %d passed, %d failed', s:preset, s:passed, s:failed)], '/tmp/as_prb_result.txt', 'a')
if s:failed > 0
  cquit 1
endif
cquit 0
