" test_user_echo.vim — 用户消息本地回显（真实桥形态）
" 前置：MOCK_NO_USER_ECHO=1（模拟 claude-agent-acp / pi-acp：不推 user_message_chunk）
" 断言：发送即回显、每轮恰一条、多行按行、仅附件不回显空行、发送失败不回显、
"       入队不回显（出队才回显）。
" 计数纪律（fix-user-echo tasks 7.1）：所有「恰 N 条」用 len(filter()) == N，
" 不用 =~#——后者只测「至少一条」，测不出双显。
" 轮次收尾用 AgentPermReject：mock 每轮挂在权限请求上，拒绝路径最短。
" 用法：MOCK_NO_USER_ECHO=1 vim -Nu NONE -n -es -S t/test_user_echo.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_user_echo_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_user_echo_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_user_echo_result.txt')

" 全 buffer 里以 prefix 开头且含 needle 的行数（计数断言的基础）
function! s:Count(prefix, needle) abort
  let l:lines = getbufline(bufnr('agent-shell-chat'), 1, '$')
  let l:pat = '^' . escape(a:prefix, '[') . (a:needle ==# '' ? '' : '.*' . escape(a:needle, '['))
  return len(filter(copy(l:lines), 'v:val =~# l:pat'))
endfunction
function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction
" 等到已结束轮次数 >= want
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
" 等权限请求真正到达。必须等它到了再答复——发完立刻 AgentPermReject 会在
" perm_id_pending 仍为 0 时执行，PermAnswer 只提示「没有挂起的权限请求」就返回，
" 权限请求永远没被答复、轮次一直挂着（实测踩坑）。用 PendingPerm() 而不是匹配
" 「Agent 请求权限」文本：上一轮的权限行还在 buffer 里，文本锚会误命中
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
" 发一条 → 等权限到达 → 拒绝 → 等该轮结束
function! s:RoundTrip(text, want_turns) abort
  call agent_shell#session#SendPromptText(a:text)
  call s:WaitPerm()
  AgentPermReject
  return s:WaitTurns(a:want_turns, 5)
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_user_echo_reg.json'
call agent_shell#sessions#ResetForTest()

AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功'
    break
  endif
endwhile

" ---- 1. 发送即回显：不等轮次结束，发完立刻可见 ----
call agent_shell#session#SendPromptText('echo-now')
call s:Check('echo_immediate', s:Count('[你]', 'echo-now') == 1)
call s:Check('echo_busy_and_pending', agent_shell#session#IsBusy() && agent_shell#session#IsTurnEchoed())
call s:WaitPerm()
AgentPermReject
call s:Check('echo_turn1_done', s:WaitTurns(1, 5))
" 轮次结束后位已清
call s:Check('echo_flag_cleared_after_turn', !agent_shell#session#TurnEchoPending())

" ---- 2. 两轮各自恰一条，顺序正确 ----
call s:Check('echo_turn2_done', s:RoundTrip('second-msg', 2))
call s:Check('echo_exactly_one_per_turn',
      \ s:Count('[你]', 'echo-now') == 1 && s:Count('[你]', 'second-msg') == 1)
let s:lines = getbufline(bufnr('agent-shell-chat'), 1, '$')
let s:i1 = index(s:lines, '[你] echo-now')
let s:i2 = index(s:lines, '[你] second-msg')
call s:Check('echo_order_matches_send_order', s:i1 >= 0 && s:i2 > s:i1)

" ---- 3. 多行：每行带前缀、空行保留、末尾换行不多行 ----
call s:Check('echo_turn3_done', s:RoundTrip("line-A\n\nline-C", 3))
call s:Check('echo_multiline_each_prefixed',
      \ s:Count('[你]', 'line-A') == 1 && s:Count('[你]', 'line-C') == 1)
call s:Check('echo_multiline_blank_line_kept',
      \ len(filter(copy(getbufline(bufnr('agent-shell-chat'), 1, '$')), 'v:val ==# "[你] "')) == 1)
" 末尾带换行：仍恰两条（line-D / line-E），不多出空续行
let s:blank_before = len(filter(copy(getbufline(bufnr('agent-shell-chat'), 1, '$')), 'v:val ==# "[你] "'))
call s:Check('echo_turn4_done', s:RoundTrip("line-D\nline-E\n", 4))
let s:blank_after = len(filter(copy(getbufline(bufnr('agent-shell-chat'), 1, '$')), 'v:val ==# "[你] "'))
call s:Check('echo_multiline_no_trailing_empty',
      \ s:Count('[你]', 'line-D') == 1 && s:Count('[你]', 'line-E') == 1 && s:blank_after == s:blank_before)

" ---- 4. 仅附件无文字：消息发出，不出现内容为空的回显行 ----
call writefile(['ATTACH-ONLY'], '/tmp/as_user_echo_att.txt')
call agent_shell#session#AddContext(agent_shell#context#CollectFile('/tmp/as_user_echo_att.txt'))
let s:blank_before = len(filter(copy(getbufline(bufnr('agent-shell-chat'), 1, '$')), 'v:val =~# "^\[你\] *$"'))
" 空输入 + 有附件：SendPromptText('') 组包出纯附件 blocks
call agent_shell#session#SendPromptText('')
call s:WaitPerm()
call s:Check('echo_attachment_only_sent', agent_shell#session#IsBusy() && len(agent_shell#session#PendingContext()) == 0)
call s:Check('echo_attachment_only_no_empty_line',
      \ len(filter(copy(getbufline(bufnr('agent-shell-chat'), 1, '$')), 'v:val =~# "^\[你\] *$"')) == s:blank_before)
" 仅附件不置位（design D6b）：agent 对它的推回（如图片占位）应照常显示
call s:Check('echo_attachment_only_not_echoed_flag', !agent_shell#session#TurnEchoPending())
AgentPermReject
call s:Check('echo_turn5_done', s:WaitTurns(5, 5))

" ---- 5. 发送失败不回显；附件不清槽 ----
AgentStop
call agent_shell#session#ClearContext()
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///x', 'mime': 'text/plain', 'text': 'X', 'label': 'keep.txt'})
call agent_shell#session#SendPromptText('never-sent')
sleep 300m
call s:Check('echo_send_fail_no_echo', s:Count('[你]', 'never-sent') == 0)
call s:Check('echo_send_fail_error_shown', s:Chat() =~# '\[ERR\]')
call s:Check('echo_send_fail_keeps_attachments', len(agent_shell#session#PendingContext()) == 1)

" ---- 6. 入队不回显；出队才回显 ----
AgentStart
" 等握手完成用**状态锚**（SessionId() 从空变非空——Stop() 会清它）：文本锚
" 'session 建立成功' 会被 buffer 里上一轮的同名行污染，循环立刻跳出、握手其实
" 还没完成，紧接着的 turn-a 撞上「会话尚未建立」发不出去（2026-12-16 实测：
" 6 次里 3 次，CI 上也间歇红）。这条与 test_perm_option.vim:199 同款
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if agent_shell#session#Running() && agent_shell#session#SessionId() !=# ''
    break
  endif
endwhile
call agent_shell#session#ClearContext()
" 第一轮挂起（busy），第二条入队
call agent_shell#session#SendPromptText('turn-a')
call s:WaitPerm()
call agent_shell#session#SendPromptText('queued-b')
" 同步锚用状态，不用固定 sleep（2026-12-13 CI 与本地各复现约 5% 的间歇红）：
" 「入队不回显」是一个**不变量**——只要第一轮还挂着（busy 且权限未答复），queued-b
" 就不可能被出队、也就不可能回显。等到「入队已完成」这个确定的状态再断言，
" 并把不变量本身（busy、队里有它）一起断进去
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if agent_shell#session#QueueDepth() == 1 && s:Chat() =~# '排队中'
    break
  endif
endwhile
call s:Check('echo_queue_not_until_dequeue',
      \ s:Count('[你]', 'turn-a') == 1 && s:Count('[你]', 'queued-b') == 0
      \ && agent_shell#session#IsBusy() && agent_shell#session#QueueDepth() == 1
      \ && s:Chat() =~# '排队中')
" 结束第一轮 → 出队发送 → 第二条回显
AgentPermReject
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if s:Count('[你]', 'queued-b') > 0
    break
  endif
endwhile
call s:Check('echo_echoed_on_dequeue', s:Count('[你]', 'queued-b') == 1)
" 位置：[你] queued-b 在第一轮收尾之后
let s:lines = getbufline(bufnr('agent-shell-chat'), 1, '$')
let s:ia = index(s:lines, '[你] turn-a')
let s:ib = index(s:lines, '[你] queued-b')
call s:Check('echo_dequeue_after_prev_turn', s:ia >= 0 && s:ib > s:ia)
AgentCancel
sleep 500m
" 收尾排队轮
AgentPermReject
sleep 300m

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
