" test_user_echo_dedupe.vim — 用户消息回显的去重（会推回的桥形态）
" 前置：默认（不设 MOCK_NO_USER_ECHO）——mock 会推 user_message_chunk，
"       它是客户端去重逻辑的测试对象。真实桥不推，但去重不能因此失守。
" 断言：本地回显 + 推回 → 恰一条（不双显）；第二轮不被第一轮吞；
"       Stop 清位（用 TurnEchoPending，不用 IsTurnEchoed——后者 Stop 后恒 false）；
"       无轮次时的推回照常显示（历史回放）。
" 计数纪律：所有「恰 N 条」用 len(filter()) == N。
" 用法：vim -Nu NONE -n -es -S t/test_user_echo_dedupe.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_dedupe_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_dedupe_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_dedupe_result.txt')

function! s:Count(prefix, needle) abort
  let l:pat = '^' . escape(a:prefix, '[') . '.*' . escape(a:needle, '[')
  return len(filter(copy(getbufline(bufnr('agent-shell-chat'), 1, '$')), 'v:val =~# l:pat'))
endfunction
function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction
function! s:WaitPerm() abort
  let l:d = localtime() + 5
  while localtime() < l:d
    sleep 100m
    if agent_shell#session#PendingPerm() > 0
      return 1
    endif
  endwhile
  return 0
endfunction
function! s:WaitTurns(want, timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 100m
    if len(split(s:Chat(), 'stopReason=')) - 1 >= a:want
      return 1
    endif
  endwhile
  return 0
endfunction
" 发一条 → 等权限 → 拒绝 → 等轮次结束
function! s:RoundTrip(text, want_turns) abort
  call agent_shell#session#SendPromptText(a:text)
  call s:WaitPerm()
  AgentPermReject
  return s:WaitTurns(a:want_turns, 5)
endfunction
" 直接给客户端喂一条 agent 的 update（不经 mock）——模拟历史回放 / 迟到推回
function! s:FeedUserChunk(text) abort
  call agent_shell#session#Dispatch({'jsonrpc': '2.0', 'method': 'session/update',
        \ 'params': {'sessionId': agent_shell#session#SessionId(), 'update': {
        \ 'sessionUpdate': 'user_message_chunk', 'content': {'type': 'text', 'text': a:text}}}})
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_dedupe_reg.json'
call agent_shell#sessions#ResetForTest()

AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功'
    break
  endif
endwhile

" ---- 1. 不双显：本地回显一条，mock 推回的那条被吞 ----
call s:Check('dedupe_turn1_done', s:RoundTrip('dedupe-one', 1))
call s:Check('dedupe_no_double', s:Count('[你]', 'dedupe-one') == 1)
" 对照：如果没有去重，mock 的推回会让它变成 2 条。确认 mock 确实推了——
" 这轮的 agent 回答在，说明轮次正常走到了推回之后的阶段
call s:Check('dedupe_mock_did_respond', s:Chat() =~# '\[AI\].*权限被拒绝')

" ---- 2. 第二轮不被第一轮吞：位在 BusyClear 被清，第二轮重新回显 ----
call s:Check('dedupe_turn2_done', s:RoundTrip('dedupe-two', 2))
call s:Check('dedupe_second_turn_not_swallowed', s:Count('[你]', 'dedupe-two') == 1)
call s:Check('dedupe_both_turns_one_each',
      \ s:Count('[你]', 'dedupe-one') == 1 && s:Count('[你]', 'dedupe-two') == 1)

" ---- 3. Stop 清位：必须用 TurnEchoPending，不能用 IsTurnEchoed ----
" IsTurnEchoed() = busy && 位；Stop 后 busy 本就是 false，用它断言恒为真，
" 测不到位有没有被清。也不能靠后续行为测：重新握手时 session/new 响应会再
" 调一次 ResetSessionState 兜底清位，把 Stop 这一次是否生效掩盖掉
call agent_shell#session#SendPromptText('then-stop')
call s:WaitPerm()
call s:Check('stop_flag_set_before_stop',
      \ agent_shell#session#IsBusy() && agent_shell#session#TurnEchoPending())
AgentStop
call s:Check('stop_clears_echo_flag',
      \ !agent_shell#session#IsBusy() && !agent_shell#session#TurnEchoPending())

" ---- 4. 无轮次时的推回照常显示（历史回放）----
" 此刻 agent 已停、无轮次进行。直接喂一条 user_message_chunk
call s:FeedUserChunk('replayed-history')
call s:Check('dedupe_replay_when_idle', s:Count('[你]', 'replayed-history') == 1)

" ---- 5. 轮次结束后到达的迟到推回照常显示（位已清，窗口关）----
AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
    break
  endif
endwhile
call s:RoundTrip('late-turn', 1)
call s:Check('late_flag_cleared_after_turn', !agent_shell#session#TurnEchoPending())
call s:FeedUserChunk('late-arrival')
call s:Check('dedupe_late_chunk_shown', s:Count('[你]', 'late-arrival') == 1)

" ---- 6. 轮次进行中、本轮尚未回显时的推回照常显示 ----
" 构造：轮次进行中（busy）但位为 false——用仅附件的轮次（D6b：不置位）。
" 此时 agent 的推回不该被吞
call agent_shell#session#SendPromptText('')
sleep 100m
if !agent_shell#session#IsBusy()
  " 空输入 + 无附件不会发送；塞一个附件让它发出
  call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///x', 'mime': 'text/plain', 'text': 'X', 'label': 'x.txt'})
  call agent_shell#session#SendPromptText('')
endif
call s:WaitPerm()
call s:Check('busy_unechoed_precondition', agent_shell#session#IsBusy() && !agent_shell#session#IsTurnEchoed())
call s:FeedUserChunk('pushed-while-busy-unechoed')
call s:Check('dedupe_busy_unechoed_not_swallowed', s:Count('[你]', 'pushed-while-busy-unechoed') == 1)
AgentPermReject
call s:WaitTurns(2, 5)

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
