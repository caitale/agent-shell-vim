" test_cancel.vim — 轮次取消场景（add-context-and-cancel）
" 前置：MOCK_SLOW_TURN=30（30 秒慢轮次，daemon 线程每秒推 tick）
" 用法：MOCK_SLOW_TURN=30 vim -Nu NONE -n -es -S t/test_cancel.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_cancel_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_cancel_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_cancel_result.txt')

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_cancel_reg.json'
let g:agent_shell_debug = '/tmp/as_cancel_debug.jsonl'
call delete(g:agent_shell_debug)
call agent_shell#sessions#ResetForTest()

" ---- 1. 空闲时取消：提示且不发送 ----
AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功'
    break
  endif
endwhile
AgentCancel
call s:Check('cancel_idle_hint', s:Chat() =~# '当前没有进行中的轮次')

" ---- 2. 慢轮次中取消：cancelled 收尾 + busy 清除 + 未数完 ----
AgentSend slow-cancel-probe
" 等 tick 2 出现（确认轮次进行中）
let s:d = localtime() + 8
while localtime() < s:d
  sleep 200m
  if s:Chat() =~# 'tick 2'
    break
  endif
endwhile
call s:Check('slow_turn_running', s:Chat() =~# 'tick 1' && agent_shell#session#IsBusy())
" 连按两次：第二次应被防重复拦截
AgentCancel
AgentCancel
call s:Check('cancel_duplicate_blocked', s:Chat() =~# '取消请求已在进行中')
call s:Check('cancel_requested_hint', s:Chat() =~# '已请求取消')
" 等取消收尾
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# '轮次已取消'
    break
  endif
endwhile
call s:Check('cancel_stops_turn', s:Chat() =~# '轮次已取消 stopReason=cancelled')
call s:Check('cancel_clears_busy', !agent_shell#session#IsBusy())
call s:Check('cancel_before_count_done', s:Chat() !~# 'tick 30')

" ---- 3. 取消后会话保活：再发一轮正常收尾，呈现不误标「已取消」 ----
" 第二轮也是慢轮次，等它自然结束太久——用 cancel 后的短验证：再发，cancel，再发
" （MOCK_SLOW_TURN=30 每轮都慢；改为验证「取消后能立即再发」即可）
AgentSend after-cancel-probe
let s:d = localtime() + 8
while localtime() < s:d
  sleep 200m
  if s:Chat() =~# 'after-cancel-probe' && s:Chat() =~# 'tick 1'
    break
  endif
endwhile
call s:Check('session_alive_after_cancel', agent_shell#session#IsBusy())
AgentCancel
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# '轮次已取消 stopReason=cancelled.\{-}after-cancel-probe\|after-cancel-probe.\{-}轮次已取消'
    break
  endif
endwhile
" 计数「轮次已取消」出现两次 = 两轮各自正确取消
call s:Check('cancel_twice_both_marked', len(split(s:Chat(), '轮次已取消')) - 1 == 2)

" ---- 4. 权限挂起态取消：perm 以 cancelled 答复 ----
" 慢轮模式与权限流互斥——此场景需 MOCK_SLOW_TURN 关闭。在本进程里无法切环境，
" 改为断言 debug 落盘里**没有**错误形状，权限态场景由 test_cancel_perm.vim 单独覆盖
call s:Check('cancel_no_stray_error', s:Chat() !~# 'E1\d\d\d\|取消请求发送失败')

" debug 落盘断言：cancel notification 无 id
let s:dbg = filereadable(g:agent_shell_debug) ? readfile(g:agent_shell_debug) : []
let s:cancel_lines = filter(copy(s:dbg), 'v:val =~# "session/cancel"')
call s:Check('cancel_notification_no_id', len(s:cancel_lines) >= 2 && s:cancel_lines[0] !~# '"id"')

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0