" probe_terminal_handoff_rev.vim — 「Vim → 终端」方向：在 Vim 里开一条会话说暗号，
" 把会话 id 写出来，交给 run_xterm_rev.sh 在终端里 --resume 验证。
" 用法（由 run_xterm_rev.sh 驱动）：
"   AS_XV_AGENT=claude|pi  AS_XV_CODE=<暗号>  AS_XV_DIR=<cwd>
"   vim -Nu NONE -n -es -S t/probe_terminal_handoff_rev.vim -c 'qa!'
" 结果：/tmp/as_xterm_rev_vim.txt（含一行 "SID <id>"）

let s:out = '/tmp/as_xterm_rev_vim.txt'
let s:agent = $AS_XV_AGENT
let s:code = $AS_XV_CODE
call writefile([], s:out)
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_xterm_rev_reg.json'
call delete('/tmp/as_xterm_rev_reg.json', 'rf')
let g:agent_shell_agents = {
    \ 'pi': {'cmd': ['env', '-u', 'NODE_OPTIONS', 'pi-acp']},
    \ 'claude': {'cmd': ['claude-agent-acp']},
    \ }
call agent_shell#sessions#ResetForTest()
" 在终端会话同一个目录下开 Vim——agent 按目录存会话
execute 'cd ' .. fnameescape($AS_XV_DIR)

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction

execute 'AgentStart ' .. s:agent
let s:d = localtime() + 20
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
    break
  endif
endwhile
if !agent_shell#session#Running()
  call writefile(['ERR agent 没起来'], s:out)
  cquit 1
endif
call writefile(['NOTE agent=' .. s:agent .. '  cwd=' .. getcwd()], s:out, 'a')

call agent_shell#session#SendPromptText('Remember this secret code word: ' .. s:code .. '. Reply with exactly: OK')
let s:d = localtime() + 40
while localtime() < s:d
  sleep 200m
  if agent_shell#session#PendingPerm() > 0
    AgentPermAllow
  endif
  if !agent_shell#session#IsBusy() && s:Chat() =~# 'stopReason='
    break
  endif
endwhile
let s:sid = agent_shell#session#SessionId()
call writefile(['NOTE 轮次结束：busy=' .. agent_shell#session#IsBusy() .. '  聊天含 OK: ' .. (s:Chat() =~# 'OK' ? '是' : '否')], s:out, 'a')
" 把这一轮新增的内容也记下来（排查用）
let s:lines = getbufline(bufnr('agent-shell-chat'), 1, '$')
let s:sep = index(s:lines, '── input ──')
for l in s:lines[max([0, s:sep - 6]) : s:sep - 1]
  call writefile(['    | ' .. strpart(l, 0, 100)], s:out, 'a')
endfor
call writefile(['SID ' .. s:sid], s:out, 'a')
AgentStop
cquit 0
