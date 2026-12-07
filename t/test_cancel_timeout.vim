" test_cancel_timeout.vim — 取消超时兜底（add-context-and-cancel design D1）
" 前置：MOCK_SLOW_TURN=30 MOCK_CANCEL_IGNORE=1（桥不响应取消）
" 用法：MOCK_SLOW_TURN=30 MOCK_CANCEL_IGNORE=1 vim -Nu NONE -n -es -S t/test_cancel_timeout.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_cancel_to_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_cancel_to_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_cancel_to_result.txt')

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_cancel_to_reg.json'
" 超时调小到 1.2s——测试不用等默认 8s
let g:agent_shell_cancel_timeout = 1200
call agent_shell#sessions#ResetForTest()

AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功'
    break
  endif
endwhile

AgentSend timeout-probe
let s:d = localtime() + 8
while localtime() < s:d
  sleep 200m
  if s:Chat() =~# 'tick 2'
    break
  endif
endwhile

" 取消——桥不响应，等超时（1.2s）触发
AgentCancel
call s:Check('timeout_requested_hint', s:Chat() =~# '已请求取消')
sleep 1800m
" 超时后：提示 + 轮次仍在进行（未自动 Stop）+ busy 保持
call s:Check('timeout_hint_shown', s:Chat() =~# 'agent 未响应取消')
call s:Check('timeout_busy_kept', agent_shell#session#IsBusy())
call s:Check('timeout_not_auto_stopped', agent_shell#session#Running())
" 超时清了 cancelling → 可重发 cancel（不再被防重复拦截）
AgentCancel
call s:Check('timeout_allows_retry', s:Chat() !~# '取消请求已在进行中')
" 第二次请求后应再次出现「已请求取消」（共两次）
call s:Check('timeout_retry_requested', len(split(s:Chat(), '已请求取消')) - 1 == 2)

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
