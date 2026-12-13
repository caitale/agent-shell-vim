" test_session_switch.vim — 切换会话：id 回退请求 + 回放抑制（fix-session-switch ①③）
" 用法：MOCK_LOAD_CASE=<case> [MOCK_LOAD_…=…] vim -Nu NONE -n -es -S t/test_session_switch.vim -c 'qa!'
"   case = pi_full       MOCK_LOAD_SHAPE=pi MOCK_LOAD_REPLAY=full（真实 pi 形态）
"          claude        默认 mock（响应带 id、回放一条）——claude 形态
"          forked        MOCK_LOAD_SHAPE=forked（响应带**不同**的 id——钉住「响应优先」）
"          timeout       MOCK_LOAD_TIMEOUT=1，超时调到 400ms
"          load_fail     MOCK_LOAD_TIMEOUT=1（load 不响应 → 用过期条目触发失败）
"          new_closes    MOCK_LOAD_TIMEOUT=1
"          autoload      MOCK_LOAD_SHAPE=pi MOCK_LOAD_REPLAY=full
"                        （**不要**设 MOCK_LOAD_TIMEOUT——这条要 load 正常响应、回放正常
"                          到达，才能钉住「握手会话的 commands_update 提前关窗 → 回放
"                          泄漏」这个具体机制。突变验证实证：初稿方案下
"                          autoload_chain_replay_suppressed 恰好红这一条）
"          steer_probe   MOCK_LOAD_TIMEOUT=1（未热身转向 → 首探 → HandleSteerResult）
"          mode_reject_busy / load_error_busy   （fix-busy-and-ctx-anchors：轮次进行中
"                        独立请求失败不碰轮次状态；无需 MOCK_LOAD_*）
"          steer_native  MOCK_LOAD_TIMEOUT=1（preset 声明 steering=native → FireSteer）
" MOCK_LOAD_TIMEOUT=1 让 load 不响应，窗口只能靠「被测的那个关窗点」关——
" 这样每个 case 测的才是它声称的那一项，而不是被 load 响应顺手关掉。
" 环境变量 MOCK_LOAD_* 在子进程启动时读取，所以按 case 分多进程跑（见 run.sh）。
" 计数断言一律 len(filter()) == N——不用 =~#（只测「至少一条」，测不出双显/残留）。
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_session_switch_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_session_switch_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_session_switch_result.txt')

let s:case = exists('$MOCK_LOAD_CASE') ? $MOCK_LOAD_CASE : 'claude'
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_session_switch_reg.json'
if s:case ==# 'steer_native'
  " mock 默认 steer_mode == 'unknown'，直接转向走的是首探不是 FireSteer。
  " 要覆盖 FireSteer 必须显式声明 native
  let g:agent_shell_agents = {'mockn': {'cmd': ['python3', s:root . '/t/mock_agent.py'], 'desc': 'n', 'steering': 'native'}}
endif
call agent_shell#sessions#ResetForTest()

function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
function! s:Chat() abort
  return join(s:Lines(), "\n")
endfunction
" 全 buffer 里含 needle 的行数（不限定前缀——用来断言「任何地方都不出现」）
function! s:Hits(needle) abort
  return len(filter(copy(s:Lines()), 'stridx(v:val, a:needle) >= 0'))
endfunction
" 等「已恢复会话」或「load 失败」出现
function! s:WaitLoad(timeout) abort
  let l:d = localtime() + a:timeout
  while localtime() < l:d
    sleep 50m
    let l:c = s:Chat()
    if l:c =~# '已恢复会话' || l:c =~# 'session/load 失败'
      return 1
    endif
  endwhile
  return 0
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
    if agent_shell#session#PendingPerm() > 0
      AgentPermReject
    endif
    if len(split(s:Chat(), 'stopReason=')) - 1 >= a:want
      return 1
    endif
  endwhile
  return 0
endfunction
" 分隔线恰一条、原样、其下无非空
function! s:SepIntact() abort
  let l:lines = s:Lines()
  if len(filter(copy(l:lines), 'v:val ==# "── input ──"')) != 1
    return 0
  endif
  if len(filter(copy(l:lines), 'stridx(v:val, "── input ──") >= 0 && v:val !=# "── input ──"')) > 0
    return 0
  endif
  let l:sep = index(l:lines, '── input ──')
  return len(filter(copy(l:lines[l:sep + 1 :]), 'v:val !~# "^\\s*$"')) == 0
endfunction

execute 'AgentStart ' .. (s:case ==# 'steer_native' ? 'mockn' : 'mock')
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running()
    break
  endif
endwhile
" 握手会话的 available_commands_update 到达（它是后面「不被吞」的对照）
sleep 300m
let s:sid0 = agent_shell#session#SessionId()
let s:cmd_before = s:Hits('[CMD]')

if s:case ==# 'pi_full' || s:case ==# 'claude'
  " ================= ① + ③ 的主路径 =================
  call agent_shell#session#LoadEntry({'sessionId': 'sess_mock_known', 'cwd': '/tmp', 'title': '可恢复的会话'}, 0)
  call s:Check('switch_window_open_after_request', agent_shell#session#IsSuppressingReplay())
  call s:Check('switch_load_done', s:WaitLoad(5))
  let s:lines = s:Lines()
  " ① 会话标识：pi 形态响应不带 id → 回退请求；claude 形态用响应的
  call s:Check('switch_sid_correct', agent_shell#session#SessionId() ==# 'sess_mock_known')
  call s:Check('switch_no_warning', s:Hits('load 响应缺 sessionId') == 0)
  " ③ 回放不呈现
  if s:case ==# 'pi_full'
    call s:Check('switch_replay_not_rendered', s:Hits('HIST-REPLAY-') == 0)
  else
    call s:Check('switch_default_replay_suppressed', s:Hits('已恢复 mock 会话') == 0)
  endif
  call s:Check('switch_restored_line_shown', len(filter(copy(s:lines), 'v:val =~# "^\\[SESS\\] 已恢复会话"')) == 1)
  call s:Check('switch_window_closed', !agent_shell#session#IsSuppressingReplay())
  " 关窗信号本身没被吞：握手那条 [CMD] 还在
  call s:Check('switch_cmds_update_kept', s:Hits('[CMD]') >= s:cmd_before)
  " ①③④ 的组合验证：回放里有多行 agent 消息，分隔线必须完好
  call s:Check('switch_sep_intact', s:SepIntact())
  " 之后的 id 真的用在后续请求上：发一条消息，mock 用当前 sid 正常回一轮
  let s:turns = len(split(s:Chat(), 'stopReason=')) - 1
  call agent_shell#session#SendPromptText('after-switch-msg')
  call s:Check('switch_echo_after_load', len(filter(copy(s:Lines()), 'v:val ==# "[你] after-switch-msg"')) == 1)
  call s:Check('switch_then_prompt_works', s:WaitTurns(s:turns + 1, 5))
  call s:Check('switch_sep_intact_after_prompt', s:SepIntact())

elseif s:case ==# 'timeout'
  " ================= 定时器兜底：响应永远不来 =================
  let g:agent_shell_replay_timeout = 400
  call agent_shell#session#LoadEntry({'sessionId': 'sess_mock_known', 'cwd': '/tmp', 'title': 'x'}, 0)
  call s:Check('replay_window_open', agent_shell#session#IsSuppressingReplay())
  sleep 1500m
  call s:Check('replay_timeout_closes_window', !agent_shell#session#IsSuppressingReplay())
  call s:Check('replay_timeout_hint_shown', s:Hits('会话加载响应较慢') == 1)
  call s:Check('replay_timeout_not_an_error', s:Hits('[ERR]') == 0)

  " ================= 发消息关窗（超时前）=================
  let g:agent_shell_replay_timeout = 5000
  call agent_shell#session#LoadEntry({'sessionId': 'sess_mock_known', 'cwd': '/tmp', 'title': 'x'}, 0)
  call s:Check('replay_reopened', agent_shell#session#IsSuppressingReplay())
  call agent_shell#session#SendPromptText('closes-by-prompt')
  " 关窗在 SendRaw 成功之后——窗口此刻应已关闭
  call s:Check('replay_prompt_closes_window', !agent_shell#session#IsSuppressingReplay())
  call s:Check('replay_prompt_echo_shown', len(filter(copy(s:Lines()), 'v:val ==# "[你] closes-by-prompt"')) == 1)
  " 超时值调大了：不应出现超时提示
  call s:Check('replay_no_timeout_hint', s:Hits('会话加载响应较慢') == 1)
  call s:WaitTurns(1, 5)
  call s:Check('replay_prompt_turn_answered', s:Hits('[AI]') > 0)

elseif s:case ==# 'forked'
  " ================= 响应优先（design D1）：响应带 id 时用响应的 =================
  " mock 默认形态下响应 id == 请求 id，「用了响应的」和「回退到请求的」区分不开。
  " MOCK_LOAD_SHAPE=forked 让响应带一个**不同**的 id——只有真正读响应才会得到它
  call agent_shell#session#LoadEntry({'sessionId': 'sess_mock_known', 'cwd': '/tmp', 'title': 'x'}, 0)
  call s:Check('forked_load_done', s:WaitLoad(5))
  call s:Check('switch_uses_response_id', agent_shell#session#SessionId() ==# 'sess_mock_forked')
  call s:Check('forked_not_request_id', agent_shell#session#SessionId() !=# 'sess_mock_known')
  call s:Check('forked_default_replay_suppressed', s:Hits('已恢复 mock 会话') == 0)
  call s:Check('forked_window_closed', !agent_shell#session#IsSuppressingReplay())

elseif s:case ==# 'load_fail'
  " ================= load 失败也要关窗（评审 B4）=================
  " agent 不会为失败的 load 推任何后续消息，不关窗窗口和定时器就悬挂到超时
  let g:agent_shell_replay_timeout = 1500
  " mock 只认 sess_mock_known；sess_mock_expired → -32602
  call agent_shell#session#LoadEntry({'sessionId': 'sess_mock_expired', 'cwd': '/tmp', 'title': '已过期会话'}, 0)
  call s:Check('load_fail_window_open', agent_shell#session#IsSuppressingReplay())
  call s:Check('load_fail_done', s:WaitLoad(5))
  call s:Check('load_fail_window_closed', !agent_shell#session#IsSuppressingReplay())
  " 关窗是响应关的，不是定时器：等过超时值也不该出现超时提示
  sleep 1800m
  call s:Check('load_fail_no_timeout_hint', s:Hits('会话加载响应较慢') == 0)
  " 会话保持不变（spec「加载失败保持现状」）
  call s:Check('load_fail_keeps_session', agent_shell#session#SessionId() ==# s:sid0)

elseif s:case ==# 'new_closes'
  " ================= load 后立刻 new：窗口关闭 =================
  let g:agent_shell_replay_timeout = 5000
  call agent_shell#session#LoadEntry({'sessionId': 'sess_mock_known', 'cwd': '/tmp', 'title': 'x'}, 0)
  call s:Check('new_window_open', agent_shell#session#IsSuppressingReplay())
  call agent_shell#session#RequestNew()
  let s:d = localtime() + 5
  while localtime() < s:d
    sleep 100m
    if s:Chat() =~# '新会话'
      break
    endif
  endwhile
  call s:Check('new_closes_replay_window', !agent_shell#session#IsSuppressingReplay())
  call s:Check('new_sid_changed', agent_shell#session#SessionId() !~# 'sess_mock_known')
  call s:Check('new_no_timeout_hint', s:Hits('会话加载响应较慢') == 0)

elseif s:case ==# 'autoload'
  " ================= 自动恢复链（评审 B1 的直接验证）=================
  " 握手 session/new 响应的处理里会调 LoadEntry 开窗；握手会话的
  " available_commands_update 紧跟着到达——初稿用它当关窗信号，会在这里把刚开的窗
  " 立刻关掉，自动恢复链的抑制 100% 失效。现在它是普通更新，不是开关。
  " 构造：登记一个会话 → AgentStop → 无参 :AgentSessionLoad 触发自动启动
  " （MOCK_LOAD_SHAPE=pi MOCK_LOAD_REPLAY=full：登记会话的回放带 HIST-REPLAY-）
  call agent_shell#sessions#Register('mock', 'sess_mock_known', '自动恢复链测试', getcwd())  " 无参恢复取当前目录的最近一条（isolate-registry-by-cwd）
  AgentStop
  let s:cmd_before = 0
  AgentSessionLoad
  let s:d = localtime() + 8
  while localtime() < s:d
    sleep 100m
    if s:Chat() =~# '已恢复会话：自动恢复链测试'
      break
    endif
  endwhile
  sleep 500m
  call s:Check('autoload_chain_loaded', agent_shell#session#SessionId() ==# 'sess_mock_known')
  " 登记会话的历史回放 0 条
  call s:Check('autoload_chain_replay_suppressed', s:Hits('HIST-REPLAY-') == 0)
  " 握手会话的 [CMD] 没被吞（它是关窗信号的对照——照常渲染）
  call s:Check('autoload_cmds_update_rendered', s:Hits('[CMD]') >= 1)
  call s:Check('autoload_window_closed', !agent_shell#session#IsSuppressingReplay())
  call s:Check('autoload_sep_intact', s:SepIntact())

elseif s:case ==# 'mode_reject_busy' || s:case ==# 'load_error_busy'
  " ===== A（fix-busy-and-ctx-anchors）：独立于轮次的请求失败，不碰轮次状态 =====
  " 修前：HandleResponse 的错误分支链末尾是 BusyClear()——模式被拒 / load 的 error
  " 都会落到底部，把进行中轮次的 busy（以及取消状态、回显位、队列出队）一并清掉，
  " 随后 busy 守卫失效。既有测试只在空闲态测过「模式被拒」，所以一直没发现。
  "
  " 列表要在进轮次**之前**渲染好：busy 中 :AgentSessionList 自己就被守卫拦住。列表
  " 为空时 LoadByNumber 报「序号无效」、根本不调 LoadEntry——那样突变（去掉 return）
  " 下 sid 也不会变，「守卫恢复」的断言就空真了
  AgentSessionList
  sleep 600m
  call s:Check('indep_list_rendered', s:Hits('[SESS] 1. 可恢复的会话') == 1)
  call agent_shell#session#SendPromptText('turn-during-independent-error')
  call s:Check('indep_turn_busy', s:WaitPerm() && agent_shell#session#IsBusy())
  if s:case ==# 'mode_reject_busy'
    AgentMode reject_me
    " 首探式异步：响应要等（立刻断言时文案还没到）
    let s:d = localtime() + 5
    while localtime() < s:d
      sleep 100m
      if s:Hits('模式切换被拒') > 0
        break
      endif
    endwhile
    call s:Check('mode_reject_keeps_busy', agent_shell#session#IsBusy())
    call s:Check('mode_reject_keeps_perm', agent_shell#session#PendingPerm() > 0)
    call s:Check('mode_reject_error_shown', s:Hits('模式切换被拒') == 1)
  else
    " 直调底层 LoadEntry 是为了模拟「load 更早发出、它的 error 在轮次期间才到」的
    " 真实时序——**绕过了 busy 守卫**（命令层的 :AgentSessionLoad 在轮次中发不出去）。
    " mock 对 sess_mock_expired 立刻回 -32602
    call agent_shell#session#LoadEntry({'sessionId': 'sess_mock_expired', 'cwd': '/tmp', 'title': 'x'}, 0)
    let s:d = localtime() + 5
    while localtime() < s:d
      sleep 100m
      if s:Hits('session/load 失败') > 0
        break
      endif
    endwhile
    call s:Check('load_error_keeps_busy', agent_shell#session#IsBusy())
    call s:Check('load_error_keeps_perm', agent_shell#session#PendingPerm() > 0)
    call s:Check('load_error_shown', s:Hits('session/load 失败') == 1)
  endif
  " A 的后果：busy 守卫恢复。列表已渲染 → 突变（busy 被误清）时这条 load 会真的
  " 执行、sid 变成 sess_mock_known → 两半都红
  let s:sid_guard = agent_shell#session#SessionId()
  AgentSessionLoad 1
  sleep 800m
  call s:Check(s:case .. '_guard_restored',
        \ s:Hits('轮次进行中') == 1
        \ && agent_shell#session#SessionId() ==# s:sid_guard)
  " 收尾：答复挂起的权限，轮次正常结束（没留下半清的状态）
  AgentPermReject
  call s:Check(s:case .. '_turn_finishes', s:WaitTurns(1, 5))
  call s:Check(s:case .. '_busy_cleared_after_turn', !agent_shell#session#IsBusy())

elseif s:case ==# 'steer_probe' || s:case ==# 'steer_native'
  " ================= 转向关窗：两条路径 =================
  " 让窗口开着（响应不来），然后转向
  let g:agent_shell_replay_timeout = 5000
  call agent_shell#session#LoadEntry({'sessionId': 'sess_mock_known', 'cwd': '/tmp', 'title': 'x'}, 0)
  call s:Check('steer_window_open', agent_shell#session#IsSuppressingReplay())
  if s:case ==# 'steer_native'
    call agent_shell#session#SteerText('steer-closes-native')
    " FireSteer 同步发送：确认发出后立刻关窗，可以立刻断言
    call s:Check('steer_closes_replay_window', !agent_shell#session#IsSuppressingReplay())
  else
    call agent_shell#session#SteerText('steer-closes-probe')
    " 首探是**异步**的：SteerText 只发出探测请求就返回，关窗与回显都在响应到达后的
    " HandleSteerResult 里。必须等结果行出现再断言（实测：立刻断言时窗口还开着，
    " 300ms 后才关——那是时机问题，不是实现问题）
    let s:d = localtime() + 5
    while localtime() < s:d
      sleep 100m
      if s:Chat() =~# '已注入当前轮次\|已开启新轮次'
        break
      endif
    endwhile
    call s:Check('steer_closes_replay_window', !agent_shell#session#IsSuppressingReplay())
  endif
  " 转向的回显与结果照常显示（窗口没吞掉）。
  " 两条路径的**响应**都是异步的——结果行要等；回显在 probe 路径也在响应之后
  let s:d = localtime() + 5
  while localtime() < s:d
    sleep 100m
    if s:Chat() =~# '已注入当前轮次\|已开启新轮次'
      break
    endif
  endwhile
  call s:Check('steer_echo_shown', s:Hits('[你·STEER] steer-closes-') == 1)
  call s:Check('steer_result_shown', s:Chat() =~# '已注入当前轮次\|已开启新轮次')
  call s:Check('steer_no_timeout_hint', s:Hits('会话加载响应较慢') == 0)
  AgentCancel
  sleep 500m
endif

AgentStop
" Stop() 关窗 + 停表
call s:Check('stop_closes_window', !agent_shell#session#IsSuppressingReplay())
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
