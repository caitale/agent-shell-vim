" probe_terminal_handoff.vim — 终端 ↔ Vim 的会话互通验证（手动跑，耗少量 token）
" 用法（由 run_xterm.sh 驱动，环境变量传参）：
"   AS_XT_AGENT=claude|pi   AS_XT_DIR=<终端会话的 cwd>   AS_XT_MODE=list|ask
"   AS_XT_SID=<要恢复的会话 id>   AS_XT_CODE=<期望的暗号>
"   vim -Nu NONE -n -es -S t/probe_terminal_handoff.vim -c 'qa!'
"
" 「编辑器↔终端互通」的真机验证。方向 ①（终端 → Vim）：在**终端里**用 agent CLI
" 非交互地开一条会话、说一个暗号；Vim 里 session/list 列得出来吗、load 之后
" agent 还认得暗号吗。方向 ②（Vim → 终端）由 shell 脚本直接调 CLI 验证。
"
"   mode=list  : 在 Vim 里 session/list，看终端里那条会话在不在列表里、排第几
"   mode=ask   : load 那条会话，问暗号，agent 答对吗
"
" 判定以 /tmp/as_xterm_vim_<agent>_<mode>.txt 为准。
" pi 的 preset 必须去掉 NODE_OPTIONS（与 probe_replay_tool.vim 同写法）。

let s:passed = 0
let s:failed = 0
let s:out = '/tmp/as_xterm_vim_' .. $AS_XT_AGENT .. '_' .. $AS_XT_MODE .. '.txt'
function! s:Note(msg) abort
  call writefile(['NOTE ' . a:msg], s:out, 'a')
endfunction
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], s:out, 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], s:out, 'a')
  endif
endfunction
call writefile([], s:out)

let s:agent = $AS_XT_AGENT
let s:mode = $AS_XT_MODE
let s:xt_dir = $AS_XT_DIR
let s:xt_sid = $AS_XT_SID
let s:code = $AS_XT_CODE
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_xterm_vim_reg.json'
call delete('/tmp/as_xterm_vim_reg.json', 'rf')
let g:agent_shell_agents = {
    \ 'pi': {'cmd': ['env', '-u', 'NODE_OPTIONS', 'pi-acp']},
    \ 'claude': {'cmd': ['claude-agent-acp']},
    \ }
call agent_shell#sessions#ResetForTest()

function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
function! s:Chat() abort
  return join(s:Lines(), "\n")
endfunction
function! s:Sid() abort
  return agent_shell#session#SessionId()
endfunction

execute 'AgentStart ' .. s:agent
let s:d = localtime() + 20
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
    break
  endif
endwhile
call s:Note('agent=' .. s:agent .. '  mode=' .. s:mode .. '  终端会话=' .. strpart(s:xt_sid, 0, 8) .. '  cwd=' .. s:xt_dir)
if !agent_shell#session#Running()
  call s:Check('agent_started', 0)
  call writefile([printf('SUMMARY %s/%s: %d passed, %d failed', s:agent, s:mode, s:passed, s:failed)], s:out, 'a')
  cquit 1
endif
call s:Check('agent_started', 1)

" 列表：不带目录参数——看 agent 返回的是不是**所有**目录的会话
AgentSessionList
let s:d = localtime() + 10
while localtime() < s:d
  sleep 100m
  if len(agent_shell#sessions#ListEntries()) > 0 | break | endif
endwhile
let s:entries = agent_shell#sessions#ListEntries()
call s:Note('session/list 返回 ' .. len(s:entries) .. ' 条')
let s:idx = 0
let s:i = 0
for e in s:entries
  let s:i += 1
  if e->get('sessionId', '') ==# s:xt_sid
    let s:idx = s:i
  endif
  if s:i <= 8
    call s:Note('  ' .. s:i .. '. ' .. strpart(e->get('title', '(无标题)'), 0, 28) .. '  cwd=' .. fnamemodify(e->get('cwd', ''), ':t') .. '  sid=' .. strpart(e->get('sessionId', ''), 0, 8) .. (e->get('sessionId', '') ==# s:xt_sid ? '  ← 终端里开的' : ''))
  endif
endfor
call s:Check('terminal_session_listed', s:idx > 0)

if s:mode ==# 'ask'
  if s:idx == 0
    " 列表里没有，直接按 id 恢复试试（看 load 本身认不认）
    call s:Note('列表里没有，直接按 id load')
    call agent_shell#session#LoadEntry({'sessionId': s:xt_sid, 'cwd': s:xt_dir, 'title': '终端会话'}, 0)
  else
    execute 'AgentSessionLoad ' .. s:idx
  endif
  let s:d = localtime() + 20
  while localtime() < s:d
    sleep 100m
    if s:Sid() ==# s:xt_sid && !agent_shell#session#IsBusy() | break | endif
  endwhile
  call s:Check('terminal_session_loaded', s:Sid() ==# s:xt_sid)
  if s:Sid() !=# s:xt_sid
    call s:Note('!! 没恢复成。聊天里的 SESS/ERR 行：')
    for l in filter(copy(s:Lines()), 'v:val =~# "^\\[\\(SESS\\|ERR\\)\\]"')
      call s:Note('    ' .. strpart(l, 0, 120))
    endfor
    AgentStop
    call writefile([printf('SUMMARY %s/%s: %d passed, %d failed', s:agent, s:mode, s:passed, s:failed)], s:out, 'a')
    cquit 1
  endif
  " 回放落定之后基线
  sleep 800m
  let s:base = index(s:Lines(), '── input ──')
  " 问暗号——**不要提暗号本身**
  call agent_shell#session#SendPromptText('What was the secret code word I asked you to remember earlier in this conversation? Reply with the code word only.')
  " 等**这一轮**的 stopReason 出现在新增区段里（回放里也可能有 stopReason，所以看区段）
  let s:d = localtime() + 40
  while localtime() < s:d
    sleep 200m
    if agent_shell#session#PendingPerm() > 0
      AgentPermAllow
    endif
    let L = s:Lines()
    let sep = index(L, '── input ──')
    if len(filter(copy(L[s:base : sep - 1]), 'stridx(v:val, "stopReason=") >= 0')) > 0
      break
    endif
  endwhile
  sleep 1500m
  let L = s:Lines()
  let sep = index(L, '── input ──')
  let s:new = join(L[s:base : sep - 1], "\n")
  call s:Check('terminal_remembered_code', stridx(s:new, s:code) >= 0)
  call s:Note('这一轮新增的内容（截断）：')
  for l in L[s:base : sep - 1]
    call s:Note('    | ' .. strpart(l, 0, 100))
  endfor
  " 互通之后这条会话还能继续用（不是只读的）
  call s:Check('terminal_session_still_usable', s:Sid() ==# s:xt_sid && !agent_shell#session#IsBusy())
endif

AgentStop
call writefile([printf('SUMMARY %s/%s: %d passed, %d failed', s:agent, s:mode, s:passed, s:failed)], s:out, 'a')
if s:failed > 0
  cquit 1
endif
cquit 0
