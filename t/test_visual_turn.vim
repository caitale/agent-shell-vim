" test_visual_turn.vim — 轮次分隔（visual-hierarchy D3）
" 需要 mock：正常结束加分隔线；取消也加；发送失败 / :AgentStop / prompt error 不加。
" 用法：
"   vim -Nu NONE -n -es -S t/test_visual_turn.vim -c 'qa!'                 （正常 / 发送失败 / Stop）
"   MOCK_SLOW_TURN=30 vim -Nu NONE -n -es -S t/test_visual_turn.vim -c 'qa!'（取消）
"   MOCK_STEER=queued_reject vim -Nu NONE -n -es -S t/test_visual_turn.vim -c 'qa!'（prompt error）
" 用 VISUAL_TURN_CASE 指定跑哪个场景；每个场景单独一个 vim 进程（环境变量在进程启动时定）
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_visual_turn_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_visual_turn_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_visual_turn_result.txt')

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction
function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
function! s:SepCount() abort
  return len(filter(copy(s:Lines()), 'v:val ==# "──────"'))
endfunction
" 某文本所在行的前一行是不是分隔线
function! s:SepBefore(text) abort
  let l:L = s:Lines()
  let l:i = index(l:L, a:text)
  return l:i > 0 && l:L[l:i - 1] ==# '──────'
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root .. '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_visual_turn_reg.json'
call agent_shell#sessions#ResetForTest()
let s:case = $VISUAL_TURN_CASE

function! s:Start() abort
  AgentStart
  let l:d = localtime() + 5
  while localtime() < l:d
    sleep 50m
    if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running() && agent_shell#session#SessionId() !=# ''
      break
    endif
  endwhile
endfunction

if s:case ==# 'normal'
  call s:Start()
  call s:Check('turn_normal_started', agent_shell#session#Running())
  " mock 默认的 prompt 会进权限挂起（[PERM] …）；到达后允许，轮次才走到 stopReason
  call agent_shell#session#SendPromptText('sep-probe')
  let s:d = localtime() + 8
  while localtime() < s:d
    sleep 100m
    if agent_shell#session#PendingPerm() >= 0
      break
    endif
  endwhile
  call s:Check('turn_normal_perm_pending', agent_shell#session#PendingPerm() >= 0 && s:SepCount() == 0)
  AgentPermAllow
  let s:d = localtime() + 8
  while localtime() < s:d
    sleep 100m
    if s:Chat() =~# '轮次结束 stopReason=end_turn'
      break
    endif
  endwhile
  call s:Check('visual_turn_separator', s:SepBefore('[ACP] 轮次结束 stopReason=end_turn'))
  call s:Check('visual_turn_separator_count', s:SepCount() == 1)
  " 分隔线在「轮次结束」行之前、在回答之后
  let s:L = s:Lines()
  let s:i = index(s:L, '──────')
  call s:Check('visual_turn_separator_after_answer', s:i > 0 && join(s:L[:s:i - 1], "\n") =~# '\[AI\]')
  " 分隔线在输入区分隔线之上（结构没被破坏）
  call s:Check('visual_turn_separator_above_input', s:i < index(s:L, '── input ──'))
  " 第二轮再结束 → 两条
  call agent_shell#session#SendPromptText('sep-probe-2')
  let s:d = localtime() + 8
  while localtime() < s:d
    sleep 100m
    if agent_shell#session#PendingPerm() >= 0
      break
    endif
  endwhile
  AgentPermAllow
  let s:d = localtime() + 8
  while localtime() < s:d
    sleep 100m
    if s:SepCount() == 2
      break
    endif
  endwhile
  call s:Check('visual_turn_separator_per_turn', s:SepCount() == 2)

elseif s:case ==# 'cancel'
  call s:Start()
  call agent_shell#session#SendPromptText('cancel-sep-probe')
  " 等 tick 2（流式块开着、轮次进行中）
  let s:d = localtime() + 8
  while localtime() < s:d
    sleep 200m
    if s:Chat() =~# 'tick 2'
      break
    endif
  endwhile
  call s:Check('cancel_in_turn', agent_shell#session#IsBusy() && s:SepCount() == 0)
  AgentCancel
  let s:d = localtime() + 6
  while localtime() < s:d
    sleep 100m
    if s:Chat() =~# '轮次已取消 stopReason=cancelled'
      break
    endif
  endwhile
  call s:Check('visual_turn_separator_on_cancel', s:SepBefore('[ACP] 轮次已取消 stopReason=cancelled'))
  call s:Check('visual_turn_separator_on_cancel_count', s:SepCount() == 1)
  call s:Check('visual_turn_cancel_not_busy', !agent_shell#session#IsBusy())
  " 流式块已收尾：Separator() 里先 EndStream()。取消后流式块本还开着（mock 取消不发
  " usage）；若没收尾，之后到达的 chunk 会拼进被取消的回答（插到分隔线之上）。
  " 用一个迟到的 chunk 验证：它必须另开 [AI] 块、落在「轮次已取消」行之下
  let s:before = len(s:Lines())
  call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': 'late-after-cancel'}})
  let s:L = s:Lines()
  let s:cancel_l = index(s:L, '[ACP] 轮次已取消 stopReason=cancelled')
  let s:late_l = index(s:L, '[AI] late-after-cancel')
  call s:Check('visual_turn_cancel_closes_stream',
        \ s:cancel_l > 0 && s:late_l > s:cancel_l && s:SepCount() == 1)

elseif s:case ==# 'sendfail'
  " agent 没启动时在 SendPromptText 入口就被拦（[ERR] agent 未启动），走不到 SendRaw。
  " 要触发 SendRaw 的失败尾部（BusyClear，不经 stopReason）：先启动、再 Stop、再发
  " 与 test_user_echo 的「发送失败不回显」同款：AgentStop 后发送 → 入口拦截 [ERR]。
  " SendRaw 真正的失败尾部（protocol.Send 返回 false）在 mock 下无法稳定触发——
  " protocol.Stop() 会让 Running() 变 false、同样被入口拦住；仓库里没有任何一条测试
  " 走到过那条尾部。它在 BusyClear() 之外，而分隔线只加在 stopReason 分支——结构上
  " 就不会加线。本场景覆盖的是「非 stopReason 的发送出口不加分隔线」
  call s:Start()
  call s:Check('sendfail_started', agent_shell#session#Running())
  AgentStop
  sleep 300m
  call s:Check('sendfail_stopped', !agent_shell#session#Running())
  call agent_shell#session#SendPromptText('no-agent')
  sleep 300m
  call s:Check('sendfail_err_shown', s:Chat() =~# '\[ERR\]')
  call s:Check('visual_turn_separator_not_on_send_fail', s:SepCount() == 0)

elseif s:case ==# 'stop'
  call s:Start()
  call agent_shell#session#SendPromptText('stop-sep-probe')
  " 慢轮次：MOCK_SLOW_TURN=30；等 tick 1 确认进行中
  let s:d = localtime() + 8
  while localtime() < s:d
    sleep 200m
    if s:Chat() =~# 'tick 1'
      break
    endif
  endwhile
  call s:Check('stop_in_turn', agent_shell#session#IsBusy() && s:SepCount() == 0)
  AgentStop
  sleep 400m
  call s:Check('stop_stopped', !agent_shell#session#Running())
  call s:Check('visual_turn_separator_not_on_stop', s:SepCount() == 0)

elseif s:case ==# 'error'
  " MOCK_STEER=queued_reject：忙时第二条 prompt 被 agent 以 error 拒绝 → 走 error 分支
  " 的 BusyClear，不经 stopReason → 不加分隔线
  call s:Start()
  " 先发一条让它忙（mock 默认会进权限挂起）
  call agent_shell#session#SendPromptText('err-first edit please')
  let s:d = localtime() + 6
  while localtime() < s:d
    sleep 100m
    if agent_shell#session#PendingPerm() >= 0
      break
    endif
  endwhile
  call s:Check('error_first_turn_pending', agent_shell#session#IsBusy())
  " 与 test_steer_modes 的 queued_reject 同款：busy 时的转向消息走 prompt（不入队），
  " agent 以 error 拒绝 → 客户端走 HandleResponse 的 error 分支 → BusyClear，不经 stopReason
  call agent_shell#session#SteerText('steer-rejected')
  let s:d = localtime() + 6
  while localtime() < s:d
    sleep 100m
    if s:Chat() =~# '请求失败（id='
      break
    endif
  endwhile
  call s:Check('error_rejected_shown', s:Chat() =~# '请求失败（id=')
  call s:Check('visual_turn_separator_not_on_error', s:SepCount() == 0)
  if agent_shell#session#Running()
    AgentStop
  endif
endif

if agent_shell#session#Running()
  AgentStop
endif
call writefile([printf('SUMMARY visual_turn[%s]: %d passed, %d failed', s:case, s:passed, s:failed)], '/tmp/as_visual_turn_result.txt', 'a')
qa!
