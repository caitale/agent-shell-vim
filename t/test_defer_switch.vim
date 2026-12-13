" test_defer_switch.vim — 轮次结束后自动切换（defer-switch-until-idle）
" busy 中带 ! 的 :AgentSessionLoad / :AgentSessionNew 登记「待切换」，轮次结束（且排队的
" 消息都发完）后自动执行。不带 ! 的行为一个字不变（既有断言全绿即是证明）。
"
" 用法：MOCK_DEFER_CASE=<case> vim -Nu NONE -n -es -S t/test_defer_switch.vim -c 'qa!'
"   case = basic      登记 / 不带 ! 的提示 / list 的提示不变 / 轮次结束自动切 / statusline 忙时标记
"          cancel     取消（cancel、! cancel、尾随空格、不忙时 cancel）/ 再次登记覆盖 / Stop 清
"          paths      取消轮次后照切 / load 失败不重发 / agent 已停则放弃 / QueueClear 悬空路径
"          queue      待切换排在两条排队消息之后
"          bare       无参 !：登记本目录最近的 / 失效条目降级 / 不忙时立即恢复 / 快照不随列表变
"          idle       不忙时带 ! 立即执行 / idle 的 statusline 标记 / new!
"
" 时序纪律（复审 B-R3）：Vim 单线程。AgentPermReject / AgentCancel 只是 ch_sendraw 就返回，
" **不 sleep 就读不到 mock 的响应**——任何「让轮次结束」之后都要等状态锚（IsBusy /
" PendingPerm / SessionId），不能立刻断言。
" **不要设 MOCK_LOAD_TIMEOUT**——这里要 load 正常响应，才能验证切换真的发生了。
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_defer_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_defer_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_defer_result.txt')

let s:case = exists('$MOCK_DEFER_CASE') ? $MOCK_DEFER_CASE : 'basic'
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_defer_reg.json'
call agent_shell#sessions#ResetForTest()

function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
function! s:Chat() abort
  return join(s:Lines(), "\n")
endfunction
function! s:Hits(needle) abort
  return len(filter(copy(s:Lines()), 'stridx(v:val, a:needle) >= 0'))
endfunction
function! s:Base() abort
  return index(s:Lines(), '── input ──')
endfunction
" 基线之后新增的行里含 needle 的条数（基线 = 分隔线行号）
function! s:NewHits(base, needle) abort
  let l:lines = s:Lines()
  let l:sep = index(l:lines, '── input ──')
  if l:sep < 0
    return 0
  endif
  return len(filter(copy(l:lines[a:base : l:sep - 1]), 'stridx(v:val, a:needle) >= 0'))
endfunction
function! s:Has() abort
  return agent_shell#session#HasDeferredSwitch()
endfunction
function! s:Sid() abort
  return agent_shell#session#SessionId()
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
" 等到不忙（顺手答复挂起的权限）
function! s:WaitIdle(timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 100m
    if agent_shell#session#PendingPerm() > 0
      AgentPermReject
    endif
    if !agent_shell#session#IsBusy()
      return 1
    endif
  endwhile
  return 0
endfunction
function! s:WaitSid(not_sid, timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 100m
    if agent_shell#session#PendingPerm() > 0
      AgentPermReject
    endif
    if s:Sid() !=# a:not_sid
      return 1
    endif
  endwhile
  return 0
endfunction
" 进轮次（挂权限请求上）
function! s:EnterTurn(label) abort
  call agent_shell#session#SendPromptText(a:label)
  return s:WaitPerm() && agent_shell#session#IsBusy()
endfunction
" 等到队列深度为 n（出队有 150ms 的 timer）
function! s:WaitQueueDepth(n, timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 50m
    if agent_shell#session#QueueDepth() ==# a:n
      return 1
    endif
  endwhile
  return 0
endfunction

AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
    break
  endif
endwhile
sleep 300m
let s:sid0 = s:Sid()
" 列表要在进轮次**之前**渲染好——busy 中 :AgentSessionList 自己被守卫拦
AgentSessionList
sleep 600m
" 1 号 = sess_mock_known（可 load）；2 号 = sess_mock_expired（必回 -32602）
call s:Check(s:case .. '_list_ready', s:Hits('[SESS] 1. 可恢复的会话') == 1)

if s:case ==# 'basic'

  call s:Check('basic_in_turn', s:EnterTurn('t-basic'))
  " ---- 不带 ! 的提示引导加 !，不登记 ----
  AgentSessionLoad 1
  call s:Check('defer_hint_without_bang',
        \ s:Hits('加 ! 可等本轮结束后自动切换') == 1 && !s:Has())
  call s:Check('defer_sid_unchanged_without_bang', s:Sid() ==# s:sid0)
  " ---- list 的提示不含「加 !」（它没有 !）----
  let s:b = s:Base()
  AgentSessionList
  call s:Check('defer_list_hint_unchanged',
        \ s:NewHits(s:b, '轮次进行中，稍后再试') == 1
        \ && s:NewHits(s:b, '加 ! 可等本轮结束后自动切换') == 0)
  " ---- 带 ! 登记：不发 RPC ----
  let s:b = s:Base()
  AgentSessionLoad! 1
  call s:Check('defer_registers_when_busy',
        \ s:Has() && s:Sid() ==# s:sid0
        \ && s:NewHits(s:b, '轮次结束后切换到') == 1
        \ && s:NewHits(s:b, ':AgentSessionLoad cancel') == 1)
  " ---- 忙时 statusline 也带标记 ----
  call s:Check('defer_statusline_marker_busy',
        \ agent_shell#session#IsBusy()
        \ && agent_shell#render#StatusLine() =~# 'agent working…'
        \ && agent_shell#render#StatusLine() =~# ' ⏳$')
  " ---- 轮次结束 → 自动切 ----
  call s:WaitIdle(6)
  call s:WaitSid(s:sid0, 6)
  sleep 800m
  call s:Check('defer_fires_on_turn_end',
        \ s:Sid() ==# 'sess_mock_known' && !s:Has()
        \ && s:Hits('轮次已结束，切换到') == 1)
  call s:Check('defer_statusline_marker_gone', agent_shell#render#StatusLine() !~# '⏳')
  " ---- 切换后的下一轮照常（槽是干净的）----
  call s:Check('basic_next_turn_ok', s:EnterTurn('t-after'))
  call s:WaitIdle(6)

elseif s:case ==# 'cancel'

  call s:Check('cancel_in_turn', s:EnterTurn('t-cancel'))
  " ---- 再次登记覆盖前次：先 2 再 1 → 只留 1 ----
  AgentSessionLoad! 2
  let s:b = s:Base()
  AgentSessionLoad! 1
  call s:Check('defer_overwrite_registered_twice', s:NewHits(s:b, '轮次结束后切换到') == 1)
  " ---- 取消 ----
  let s:b = s:Base()
  AgentSessionLoad cancel
  call s:Check('defer_cancel',
        \ !s:Has() && s:NewHits(s:b, '已取消待切换') == 1)
  " 再敲一次 → 没有待切换
  let s:b = s:Base()
  AgentSessionLoad cancel
  call s:Check('defer_cancel_twice', s:NewHits(s:b, '没有待切换') == 1)
  " ---- ! cancel 也是取消（先于 force 判断）----
  AgentSessionLoad! 1
  AgentSessionLoad! cancel
  call s:Check('defer_cancel_with_bang', !s:Has())
  " ---- 尾随空格的 cancel ----
  execute 'AgentSessionLoad cancel  '
  call s:Check('defer_cancel_trailing_space', s:Hits('序号无效') == 0)
  AgentSessionLoad! 1
  execute 'AgentSessionLoad cancel  '
  call s:Check('defer_cancel_trailing_space_works', !s:Has())
  " ---- 轮次结束：不切（槽是空的）----
  call s:WaitIdle(6)
  sleep 800m
  call s:Check('defer_cancelled_not_fired',
        \ s:Sid() ==# s:sid0 && s:Hits('轮次已结束，切换到') == 0)
  " ---- Stop 清 ----
  call s:Check('cancel_in_turn_2', s:EnterTurn('t-stop'))
  AgentSessionLoad! 1
  let s:b = s:Base()
  AgentStop
  call s:Check('defer_cleared_on_stop',
        \ !s:Has() && s:NewHits(s:b, '待切换已清除') == 1)
  " ---- 不忙时 cancel ----
  AgentStart
  let s:d = localtime() + 5
  while localtime() < s:d
    sleep 50m
    if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
      break
    endif
  endwhile
  let s:b = s:Base()
  AgentSessionLoad cancel
  call s:Check('defer_cancel_while_idle', s:NewHits(s:b, '没有待切换') == 1)

elseif s:case ==# 'paths'

  " ---- 取消轮次后照切（mock 立即回 stopReason=cancelled）----
  call s:Check('paths_in_turn', s:EnterTurn('t-cancel-turn'))
  AgentSessionLoad! 1
  AgentCancel
  call s:WaitSid(s:sid0, 8)
  sleep 800m
  call s:Check('defer_fires_on_cancel', s:Sid() ==# 'sess_mock_known' && s:Hits('轮次已结束，切换到') == 1)
  " 此刻当前会话是 known——后面「没切走」的断言以它为准
  let s:cur = s:Sid()
  " ---- load 失败不重发（突变 ③ 的锚）：2 号必回 -32602 ----
  AgentSessionList
  sleep 600m
  call s:Check('paths_in_turn_2', s:EnterTurn('t-fail'))
  " 计数用基线锚——前面 defer_fires_on_cancel 已经打过 1 条「轮次已结束，切换到」
  let s:cnt_base = s:Hits('轮次已结束，切换到')
  AgentSessionLoad! 2
  call s:WaitIdle(6)
  let s:d = localtime() + 5
  while localtime() < s:d
    sleep 100m
    if s:Hits('session/load 失败') > 0 | break | endif
  endwhile
  call s:Check('defer_load_fail_no_retry_first',
        \ !s:Has() && s:Hits('轮次已结束，切换到') == s:cnt_base + 1)
  " 再跑一轮——失败的 load 不该被重发
  call s:EnterTurn('t-after-fail')
  call s:WaitIdle(6)
  sleep 500m
  call s:Check('defer_load_fail_no_retry_second', s:Hits('轮次已结束，切换到') == s:cnt_base + 1)
  " ---- agent 已停则放弃：绕过 session.Stop() 的清理，用 Dispatch 触发 BusyClear ----
  AgentSessionList
  sleep 600m
  call s:Check('paths_in_turn_3', s:EnterTurn('t-stopped'))
  AgentSessionLoad! 1
  call agent_shell#protocol#Stop()
  let s:b = s:Base()
  call agent_shell#session#Dispatch({'id': 999, 'result': {'stopReason': 'end_turn'}})
  sleep 300m
  call s:Check('defer_gives_up_if_stopped',
        \ !s:Has() && s:NewHits(s:b, '待切换放弃') == 1 && s:Sid() ==# s:cur)
  " ---- QueueClear 悬空路径（复审 B-R3 的时序）----
  AgentStart
  let s:d = localtime() + 5
  while localtime() < s:d
    sleep 50m
    if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
      break
    endif
  endwhile
  AgentSessionList
  sleep 600m
  call s:Check('paths_in_turn_4', s:EnterTurn('t-qclear'))
  call agent_shell#session#SendPromptText('queued-one')
  call s:Check('defer_qclear_queued', agent_shell#session#QueueDepth() == 1)
  AgentSessionLoad! 1
  call s:Check('defer_qclear_registered', s:Has())
  AgentPermReject
  " 等：轮次已结束、队首还没出队（150ms 窗口）、待切换还在
  call s:WaitIdle(6)
  call s:Check('defer_qclear_window',
        \ !agent_shell#session#IsBusy() && agent_shell#session#QueueDepth() == 1 && s:Has())
  let s:sid_before = s:Sid()
  AgentQueueClear
  sleep 1500m
  call s:Check('defer_not_orphaned_by_queueclear',
        \ !s:Has() && s:Sid() ==# 'sess_mock_known'
        \ && s:Hits('轮次已结束，切换到') >= 1)

elseif s:case ==# 'queue'

  " ---- 两条排队消息都发完才切 ----
  call s:Check('queue_in_turn', s:EnterTurn('t-q1'))
  call agent_shell#session#SendPromptText('q-a')
  call agent_shell#session#SendPromptText('q-b')
  call s:Check('defer_queue_two', agent_shell#session#QueueDepth() == 2)
  AgentSessionLoad! 1
  call s:Check('defer_queue_registered', s:Has())
  " 第 1 轮结束 → 队首出队 → 第 2 轮开始（挂在权限上）→ 不切
  AgentPermReject
  call s:WaitPerm()
  call s:Check('defer_after_queue_first',
        \ agent_shell#session#IsBusy() && s:Has() && s:Sid() ==# s:sid0
        \ && agent_shell#session#QueueDepth() == 1
        \ && s:Hits('轮次已结束，切换到') == 0)
  " 第 2 轮结束 → 第二条出队 → 第 3 轮开始 → 仍不切
  AgentPermReject
  call s:WaitPerm()
  call s:Check('defer_after_queue_second',
        \ agent_shell#session#IsBusy() && s:Has() && s:Sid() ==# s:sid0
        \ && agent_shell#session#QueueDepth() == 0
        \ && s:Hits('轮次已结束，切换到') == 0)
  " 第 3 轮结束 → 队列空 → 才切
  AgentPermReject
  call s:WaitSid(s:sid0, 8)
  sleep 800m
  call s:Check('defer_after_queue_fires',
        \ s:Sid() ==# 'sess_mock_known' && !s:Has()
        \ && s:Hits('轮次已结束，切换到') == 1)

elseif s:case ==# 'bare'

  " ---- 无参 !：登记本目录最近的一条（from_registry = true）----
  call agent_shell#sessions#Register('mock', 'sess_mock_known', '本目录最近的', getcwd())
  call s:Check('bare_in_turn', s:EnterTurn('t-bare'))
  let s:b = s:Base()
  AgentSessionLoad!
  call s:Check('defer_bare_load_registers',
        \ s:Has() && s:Sid() ==# s:sid0
        \ && s:NewHits(s:b, '轮次结束后切换到 本目录最近的') == 1)
  call s:WaitIdle(6)
  call s:WaitSid(s:sid0, 8)
  sleep 800m
  call s:Check('defer_bare_load_fires', s:Sid() ==# 'sess_mock_known')
  " ---- 无参 ! 的目标是失效条目 → 自动 load 失败 → 登记表里那条被清（from_registry 透传的意义）----
  call agent_shell#sessions#Register('mock', 'sess_mock_expired', '过期的', getcwd())
  " 上一轮切成了 known；这一轮的目标 expired 会失败，当前会话应保持 known
  let s:cur = s:Sid()
  call s:Check('bare_in_turn_2', s:EnterTurn('t-expired'))
  let s:b = s:Base()
  AgentSessionLoad!
  call s:Check('defer_bare_load_registers_expired', s:Has())
  call s:WaitIdle(6)
  let s:d = localtime() + 5
  while localtime() < s:d
    sleep 100m
    if s:Hits('session/load 失败') > 0 | break | endif
  endwhile
  sleep 300m
  let s:reg_ids = map(copy(agent_shell#sessions#Registry()), 'v:val.sessionId')
  call s:Check('defer_bare_load_expired_downgrades',
        \ index(s:reg_ids, 'sess_mock_expired') == -1
        \ && s:Hits('登记条目已失效并清除') >= 1)
  " ---- 快照不随列表变：把 known 放到 2 号，登记后再把 2 号换成别的 ----
  call agent_shell#sessions#SetListEntries([
        \ {'sessionId': 'x1', 'title': 'x1', 'cwd': '/tmp', 'updatedAt': ''},
        \ {'sessionId': 'sess_mock_known', 'title': 'known', 'cwd': '/tmp', 'updatedAt': ''},
        \ ])
  let s:cur = s:Sid()
  call s:Check('bare_in_turn_3', s:EnterTurn('t-snap'))
  AgentSessionLoad! 2
  call s:Check('defer_snapshot_registered', s:Has())
  call agent_shell#sessions#SetListEntries([
        \ {'sessionId': 'x1', 'title': 'x1', 'cwd': '/tmp', 'updatedAt': ''},
        \ {'sessionId': 'sess_mock_expired', 'title': 'now-expired', 'cwd': '/tmp', 'updatedAt': ''},
        \ ])
  call s:WaitIdle(6)
  " 快照目标是 known：登记时它在 2 号；若实现用的是刷新后的 2 号（expired）则切不走
  call s:WaitSid(s:cur, 8)
  sleep 800m
  call s:Check('defer_snapshot_not_index', s:Sid() ==# 'sess_mock_known')

elseif s:case ==# 'idle'

  " ---- 不忙时带 ! 立即执行，从不登记 ----
  AgentSessionLoad! 1
  call s:WaitSid(s:sid0, 6)
  sleep 500m
  call s:Check('defer_idle_bang_immediate',
        \ s:Sid() ==# 'sess_mock_known' && s:Hits('轮次结束后切换到') == 0)
  " ---- 不忙时无参 ! = 普通无参恢复 ----
  " 先 new（此刻当前会话是握手会话），再登记 known 为本目录最近的一条。
  " **顺序不能反**：new 出来的会话会成为「本目录最近的一条」，之后再无参 load
  " 恢复的就是它自己（实测：mock 对刚 new 的会话回 not found，还顺手清了登记条目）
  AgentSessionNew
  let s:d = localtime() + 5
  while localtime() < s:d
    sleep 100m
    if s:Sid() !=# 'sess_mock_known' | break | endif
  endwhile
  let s:sid_new = s:Sid()
  call agent_shell#sessions#Register('mock', 'sess_mock_known', '最近的', getcwd())
  call s:Check('idle_before_bare', s:sid_new !=# 'sess_mock_known' && !agent_shell#session#IsBusy())
  let s:b = s:Base()
  AgentSessionLoad!
  call s:WaitSid(s:sid_new, 6)
  sleep 500m
  call s:Check('defer_bare_load_idle_immediate',
        \ s:Sid() ==# 'sess_mock_known' && s:NewHits(s:b, '轮次结束后切换到') == 0)
  " ---- 不忙时的 statusline 标记（150ms 窗口里会出现的形态）----
  call agent_shell#session#DeferSwitch('new')
  call s:Check('defer_statusline_marker_idle', agent_shell#render#StatusLine() =~# ' ⏳$')
  call agent_shell#session#CancelDeferredSwitch()
  call s:Check('defer_statusline_marker_idle_gone', agent_shell#render#StatusLine() !~# '⏳')
  " ---- new! ----
  call s:Check('idle_in_turn', s:EnterTurn('t-new'))
  let s:sid_before_new = s:Sid()
  AgentSessionNew!
  call s:Check('defer_new_session_registered', s:Has() && s:Sid() ==# s:sid_before_new)
  call s:WaitIdle(6)
  call s:WaitSid(s:sid_before_new, 8)
  sleep 800m
  call s:Check('defer_new_session',
        \ s:Sid() !=# s:sid_before_new && s:Sid() !=# 'sess_mock_known' && !s:Has())

endif

if agent_shell#session#Running()
  AgentStop
endif
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
