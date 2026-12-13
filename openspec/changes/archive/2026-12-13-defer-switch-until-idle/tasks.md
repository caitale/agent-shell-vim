# Tasks: defer-switch-until-idle

## 1. 状态与出口

- [x] 1.1 `session.vim` 新增 `var deferred_switch: dict<any> = {}`（`{kind: 'load', entry: {...}, from_registry: bool}` 或 `{kind: 'new'}`；空 = 没有）。注释写明：**独立于轮次状态**，不参与 busy / 队列 / 取消的任何判断
- [x] 1.2 新增 `export def DeferSwitch(kind: string, entry: dict<any> = {}, from_registry: bool = false)`：写入槽（覆盖）、打一行 `[SESS] ⏳ 轮次结束后切换到 <标签>（:AgentSessionLoad cancel 取消）`、调 `render.NotifyBusyChanged()`
- [x] 1.3 新增 `export def CancelDeferredSwitch(): bool`：槽非空 → 清空、打 `[SESS] 已取消待切换`、`NotifyBusyChanged()`、返回 true；槽空 → 打 `[SESS] 没有待切换`、返回 false
- [x] 1.4 新增 `export def HasDeferredSwitch(): bool`（供 `render.StatusLine()` 与测试用）
- [x] 1.5 新增 `def RunDeferredSwitch()`（design D2–D4）：槽空 → return；**队列非空 → return**（排队消息先发，那一轮结束会再回来）；槽非空且队列空 → **先清槽** → `NotifyBusyChanged()` → `!Running()` 则打「待切换放弃：agent 已停止」并 return → 打「轮次已结束，切换到 …」→ `kind == 'new'` 调 `RequestNew()`，否则 `LoadEntry(entry, from_registry)`（**透传**，让来自登记表的目标照常走「失效条目降级」）
- [x] 1.6 `BusyClear()` 末尾、`ScheduleDequeue()` **之后**加 `RunDeferredSwitch()`
- [x] 1.7 **两条悬空路径补调**（design D2）：`QueueClear()` 在 `!busy` **且 `n > 0`**（确实清掉了东西）时调 `RunDeferredSwitch()`；`DequeueFire()` 的清空分支条件是 `!Running() || busy || empty(queue)` 三者合并——**只在 `!busy && !protocol.Running()` 时**补调（不判 busy 的话，150ms 内用户发新消息也会进这个分支，在忙态触发切换就错了）
- [x] 1.8 `ResetSessionState()` 里清 `deferred_switch`：非空时清空、打一行 `[SESS] 待切换已清除`、**并调 `render.NotifyBusyChanged()`**（`Stop()` 里它在 `if busy` 之前，不忙时进来没人刷 statusline）

## 2. 命令入口

- [x] 2.1 `plugin/agent-shell.vim`：`AgentSessionLoad` 与 `AgentSessionNew` 加 `-bang`，按实测的写法 `call sessions.LoadDispatch(<q-args>, '<bang>' ==# '!' ? 1 : 0)`（`<bang>` 展开成字面 `!` / 空串，**不能直接当实参**）。**命令数保持 30**
- [x] 2.2 `sessions.vim`：`LoadDispatch(arg: string, force: number = 0)`、`LoadLatest(force: number = 0)`、`LoadByNumber(n: number, force: number = 0)`、`NewSession(force: number = 0)`——**`force` 必须有默认值**（评审 B6：`t/test_context.vim:319` 无参调 `NewSession()`，没有默认值会 E119）
- [x] 2.3 `LoadDispatch` 开头：**先 `trim(arg)`** 再判 `==# 'cancel'` → `session.CancelDeferredSwitch()` 并 return（先于 busy 守卫与 `force` 判断——忙不忙、带不带 `!` 都一样；复审实测 `<q-args>` **保留尾部空格**，不 trim 的话 `cancel  ` 会落到 `LoadByNumber(0)` →「序号无效」）
- [x] 2.4 busy 分支：`force` 为假 → **load / new** 的原提示后追加「（加 `!` 可等本轮结束后自动切换）」；**`:AgentSessionList` 的提示不变**（它没有 `!`，评审 B5）。`force` 为真 → 登记待切换并 return，**不发送 RPC**：
  - `LoadLatest`：`Latest()` 为空时仍走原来的空提示（没有目标可登记）；非空 → `session.DeferSwitch('load', Latest(), true)`
  - `LoadByNumber(n)`：`EntryByNumber(n)` 为空时走原来的「序号无效」提示；非空 → `DeferSwitch('load', EntryByNumber(n), false)`（**存快照**）
  - `NewSession`：`DeferSwitch('new')`
- [x] 2.5 不忙时 `force` 为真 → 与 `force` 为假走同一条路（立即执行），不登记——**带序号、无参、`new` 三种都是**。无参 `!` 不忙时就是普通的无参恢复（评审 B1）

## 3. 可见性

- [x] 3.1 `render.vim` `StatusLine()`：**两个分支的尾部都追加** ` ⏳`（design D7，评审 B3——待切换只能在忙时登记，只在空闲时画的话等待全程不可见）：`var defer = session.HasDeferredSwitch() ? ' ⏳' : ''`
- [x] 3.2 `NotifyBusyChanged()`：**先判 `bufwinnr(b) != -1`，再分「`busy_timer == 0` → 起表 / 否则 → `win_execute(win_getid(w), 'redrawstatus')`」**（复审 W2——直接加 `else` 会误伤「忙但窗口没显示」的 headless 场景；裸 `:redrawstatus` 在光标位于别的窗口时不重画聊天窗）。不开新 timer

## 4. 测试（`t/test_defer_switch.vim`，新建；按 case 分子进程，仿 `test_session_switch.vim` 的 `WaitPerm` / `WaitTurns`）

- [x] 4.1 基本流程：
  - `defer_registers_when_busy`：busy 中 `AgentSessionLoad! 1` → `HasDeferredSwitch()` 为真、聊天里「轮次结束后切换到」恰 1 条、**`SessionId()` 未变**、登记行含「:AgentSessionLoad cancel」
  - `defer_hint_without_bang`：busy 中不带 `!` 的 `AgentSessionLoad 1` → 提示含「加 `!`」、`HasDeferredSwitch()` 为假
  - `defer_list_hint_unchanged`：busy 中 `AgentSessionList` → 提示**不含**「加 `!`」（它没有 `!`）
  - `defer_fires_on_turn_end`：登记后 `AgentPermReject` 让轮次结束 → 等到 `SessionId()` 变成目标、`HasDeferredSwitch()` 为假
  - `defer_fires_on_cancel`：登记后 `AgentCancel` → mock 立即回 `stopReason=cancelled`（无需手答权限）→ 切换照样发生
  - `defer_after_queue`：进轮次**之前**先 `AgentSessionList`；busy 中 `AgentSend` 两条入队，再登记待切换 → `WaitPerm` + `AgentPermReject` 让轮次结束 → **此时不切**（队首消息出队、新一轮开始）→ 再让这一轮结束 → **仍不切**（第二条出队）→ 再结束 → 才切。**步进用 `WaitPerm()` 当锚，不要在 `Reject` 后的 150ms 空隙里立刻断言 `IsBusy()`**
  - `defer_cancel`：登记后 `:AgentSessionLoad cancel` → 槽清空、提示「已取消」；之后轮次结束不切。再敲一次 → 提示「没有待切换」
  - `defer_cancel_while_idle`：不忙时 `:AgentSessionLoad cancel` → 也是「没有待切换」，不发 RPC
  - `defer_overwrite`：进轮次前先 `AgentSessionList`；先登记 `2` 再登记 `1` → 轮次结束后切到 1 号的 `sess_mock_known`（**B 要选能加载的**——默认 mock 只有 1 号可 load）
  - `defer_bare_load_registers`（复审 B-R2——无参 `!` 必须有覆盖）：进轮次前 `Register('mock', 'sess_mock_known', …, getcwd())`（让本目录的最近一条是 known）→ busy 中**无参** `AgentSessionLoad!` → `HasDeferredSwitch()` 为真、登记的是 known（`DeferSwitch` 收到 `from_registry = true`）→ 轮次结束 → 切到 known。**没有这条的话，伪代码里硬编码 `false` 全套测试照样全绿**
  - `defer_bare_load_expired_downgrades`：`Register('mock', 'sess_mock_expired', …, getcwd())` → busy 中无参 `AgentSessionLoad!` → 轮次结束 → 自动 load 失败 → **登记表里 expired 那条被清掉**（走的是「失效条目降级」——这是 `from_registry` 透传的意义）
  - `defer_bare_load_idle_immediate`：不忙时无参 `AgentSessionLoad!` → 与不带 `!` 一样立即恢复，从未登记
  - `defer_cancel_with_bang`：`:AgentSessionLoad! cancel` → 也是取消（先于 `force` 判断）
  - `defer_cancel_trailing_space`：`:AgentSessionLoad cancel  `（尾随空格）→ 仍是取消，不是「序号无效」
  - `defer_new_session`：busy 中 `AgentSessionNew!` → 轮次结束后是新会话（sid 变、且不是列表里的任何一个）
  - `defer_snapshot_not_index`（评审 B4 的构造）：`sessions.SetListEntries([...])` 把 `sess_mock_known` 放到 2 号 → 进轮次 → `AgentSessionLoad! 2` → **再 `SetListEntries` 把 2 号换成 `sess_mock_expired`** → 轮次结束 → 断言 `SessionId() ==# 'sess_mock_known'`（登记时的那一项，不是刷新后的）
  - `defer_idle_bang_immediate`：不忙时 `AgentSessionLoad! 1` → 立即切换、从未登记
  - `defer_cleared_on_stop`：登记后 `AgentStop` → `HasDeferredSwitch()` 为假、聊天含「待切换已清除」
  - `defer_gives_up_if_stopped`（评审 W5 的构造，复审实测可造）：进轮次前先 `AgentSessionList`；登记后直接调 `protocol.Stop()`（绕过 `session.Stop()` 的清理）→ 进程已死不会回包，用 `Dispatch({'id': 999, 'result': {'stopReason': 'end_turn'}})` 触发 `BusyClear()` → 提示「待切换放弃」、`SessionId()` 不变
  - `defer_load_fail_no_retry`（评审 W4，突变 ③ 的锚）：busy 中 `AgentSessionLoad! 2`（默认 mock 的 2 号必回 -32602）→ 结束第 1 轮，等「session/load 失败」→ 断言 `!HasDeferredSwitch()` 且「轮次已结束，切换到」恰 1 条 → **再跑完第 2 轮**，断言仍恰 1 条（失败的 load 没有被重发）
  - `defer_not_orphaned_by_queueclear`（评审 W1 的路径 1；**复审 B-R3 重写了时序**）：进轮次前先 `AgentSessionList`；busy 中入队 1 条 + 登记待切换 → `AgentPermReject` → **等到 `!IsBusy()`**（不要在 `Reject` 后立刻动——Vim 单线程，`Reject` 只是 `ch_sendraw` 就返回，不 `sleep` 就读不到 mock 的响应，此刻 `busy` 仍为真，`QueueClear` 的 `!busy` 守卫不命中，突变 ⑤ 会假绿）→ 断言此刻 `!IsBusy() && QueueDepth() == 1 && HasDeferredSwitch()`（150ms 窗口里：轮次已结束、队首还没出队、待切换还在）→ `:AgentQueueClear` → 断言 `HasDeferredSwitch()` 在 1 秒内为假**且** `SessionId()` 变成了目标（是 `QueueClear` 的补调执行了切换，不是悬空）
  - `defer_statusline_marker_busy`：**busy 中登记后** `render.StatusLine()` 以 busy 帧开头**且以 `⏳` 结尾**；取消后不以 `⏳` 结尾
  - `defer_statusline_marker_idle`：不忙时手工 `DeferSwitch` → `StatusLine()` 以 `⏳` 结尾（这是队列非空的 150ms 间隙里会出现的形态）
- [x] 4.2 突变验证（在副本的 `t/` 目录里跑）：
  - ① 去掉 `BusyClear()` 里的 `RunDeferredSwitch()` → `defer_fires_on_turn_end` 红
  - ② `RunDeferredSwitch` 去掉「队列非空 → return」→ `defer_after_queue` 红（切换会插在两条排队消息之间）
  - ③ **清槽从 `RunDeferredSwitch` 里拿掉**（只靠 `ResetSessionState` 清）→ `defer_load_fail_no_retry` 红（第 2 轮结束后又发了一次失败的 load，计数变 2）
  - ④ 去掉 `ResetSessionState` 里的清理 → `defer_cleared_on_stop` 红
  - ⑤ 去掉 `QueueClear` 的补调 → `defer_not_orphaned_by_queueclear` 红
- [x] 4.3 挂进 `t/run.sh`

## 5. 回归与对账

- [x] 5.1 既有断言全部不变：`queue_new_busy_guarded`（`t/test_protocol_session.vim:609`）、`test_session_switch.vim` 里的 busy 守卫断言——不带 `!` 的行为一个字不改
- [x] 5.2 全量 `./t/run.sh` 两连跑 + 按断言名对账（基线 396）

## 6. 评审、verify 与归档

- [x] 6.1 初评 6B / 6W / 4N 已全部落位（见 design / tasks 的「评审 Bn / Wn」标注）。**结构性改动（取消方式、statusline 两个分支、两条悬空路径）后必须复审**
- [x] 6.2 verify 三维 → archive → 合并 spec delta（session-management：MODIFIED + ADDED）
- [x] 6.3 README：会话管理一节补 `!` 的用法；Backlog 里「并行多会话」标注「选项 A 已做，B / C 仍搁置」
- [x] 6.4 提交 → push → CI 绿。**发版与否另问**（新增用户可见的入口 → minor）
