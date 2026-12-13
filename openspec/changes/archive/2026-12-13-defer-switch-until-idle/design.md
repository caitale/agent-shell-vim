# Design: defer-switch-until-idle

## Context

轮次的生命周期与出口：

```vim
def BusyClear()                 # 所有轮次出口的必经点
  if busy
    busy = false
    render.NotifyBusyChanged()
  endif
  render.EndStream()
  ClearCancelling()
  echoed_this_turn = false
  ScheduleDequeue()             # 队列非空 → 150ms 后 DequeueFire → FirePrompt → busy = true
enddef
```

- `BusyClear()` 的三处调用（对照代码，评审 B2 纠正）：`HandleResponse` 的 prompt 错误响应、`HandleResponse` 的正常 `stopReason`（含 `cancelled`——取消后等 `stopReason=cancelled` 到达才清 busy，见 `Cancel` 的注释「提前清会让队列误出队」）、**`SendRaw()` 失败**。
- **`CancelTimeout()` 不调 `BusyClear()`**：agent 不响应取消时它只清 `cancelling` 并**刻意保持 busy**（`t/test_cancel_timeout.vim` 的 `timeout_busy_kept` 钉死了这个契约）——取消超时意味着轮次还在跑，所以它**不触发**待切换。这正是本 change 想要的：绝不在一个还在跑的轮次上切换
- **`Stop()` 不走 `BusyClear()`**——它自己调 `ResetSessionState()`，在 busy 分支**之前**（备忘里的设计依赖）
- 队列：`queue: list<dict<any>>`，每项带 `sid`；`DequeueFire` 有三重守卫（`Running` / 非 busy / 队首 sid == 当前会话）
- 命令层的 busy 守卫 4 处（`sessions.vim`：`ListSessions` / `LoadByNumber` / `LoadLatest` / `NewSession`）
- `LoadEntry(entry, from_registry)` 与 `RequestNew()` 都是**发一个 RPC 就返回**

## Goals / Non-Goals

**Goals**：轮次进行中登记「结束后切过去」，走开即可；排队消息先发完；可取消；执行时重新校验。

**Non-Goals**：不碰任何轮次状态；不新增命令；不给 `:AgentSessionList` 加 `!`；不做轮询。

## Decisions

### D1：状态——一个独立于轮次的单槽位

```vim
# 待切换：{kind: 'load', entry: {sessionId, cwd, title, updatedAt}, from_registry: bool} 或 {kind: 'new'}
# 空 = 没有。独立于轮次状态——只在轮次出口被检查，不参与 busy / 队列的任何判断
var deferred_switch: dict<any> = {}
```

- **单槽位**：再次设置覆盖前一次（用户改主意了，以最后一次为准）
- **存快照不存序号**：等待期间 `:AgentSessionList` 可能刷新，序号 2 就指向别的会话了。`LoadByNumber` 被拦下时把 `EntryByNumber(n)` 整条拷进 `entry`（它含 `sessionId` / `cwd` / `title` / `updatedAt`，够 `LoadEntry` 用；**没有 `preset`**——那是登记表条目才有的）
- **`kind: 'new'`**：`:AgentSessionNew!` 不需要目标，只记「要新建」。新建用的 cwd 是**执行时**的 `getcwd()`——与不带 `!` 时一致

### D2：触发点——`BusyClear()` 末尾、`ScheduleDequeue()` 之后

```vim
  ScheduleDequeue()
  RunDeferredSwitch()           # 新增：队列空且不忙才执行
enddef

def RunDeferredSwitch()
  if empty(deferred_switch)
    return
  endif
  if !empty(queue)
    # 排队的消息还没发完——DequeueFire 会开新一轮，那一轮的 BusyClear 会再回到这里
    return
  endif
  …执行…
enddef
```

- **为什么排在 `ScheduleDequeue()` 之后**：语义是「我排的话说完再切」。`ScheduleDequeue` 只起 timer、不改 `queue`，所以此刻 `empty(queue)` 准确反映「还有没有排队的」
- **不忙的保证**：`BusyClear()` 进来时刚把 `busy` 置假；`DequeueFire` 要 150ms 后才把它置真。此刻不忙
- **两条会让待切换悬空的路径**（评审 W1 找到的）——都要补 `RunDeferredSwitch()`：
  1. **150ms 出队窗口内 `:AgentQueueClear`**：它清队、停表，之后不会再进 `BusyClear()`。`QueueClear()` 在 `!busy` **且确实清掉了东西**（`n > 0`）时补调一次——避免测试里手工登记后对着空队列清一次误触发
  2. **绕过 `Stop()` 的 `protocol.Stop()`**：进程死了，`DequeueFire` 命中 `!Running()` 直接清队 `return`。`DequeueFire()` 的「清空队列并 return」分支里，**只在 `!busy && !protocol.Running()` 时**补调一次（此时 `RunDeferredSwitch` 会因 `!Running()` 放弃并提示）。那个分支的条件是 `!Running() || busy || empty(queue)` 三者合并——**不能无条件补调**：150ms 内用户发了新消息令 `busy = true` 时也会进它，在忙态触发切换就错了。生产里这条不可达（`protocol.Stop()` 只经 `session.Stop()` 调，那里已清槽），它是防御
- **`DequeueFire` 的「队首 sid != 当前会话」分支在有待切换时不可达**（评审核实）：`session_id` 的 4 处赋值都紧跟 `ResetSessionState()`，而那里会清待切换
- **自然形成「排队的都发完才切」**：出队的那一轮结束 → 又进 `BusyClear()` → 又查待切换

### D3：执行——先清槽再发 RPC（防重入）

```vim
def RunDeferredSwitch()
  …守卫…
  var target = deferred_switch
  deferred_switch = {}          # **先清**，再发——见下
  render.NotifyBusyChanged()    # 让 statusline 的等待标记消失
  if !protocol.Running()
    render.Log('SESS', '待切换放弃：agent 已停止')
    return
  endif
  render.Log('SESS', $'轮次已结束，切换到 {TargetLabel(target)}')
  if target['kind'] ==# 'new'
    RequestNew()
  else
    LoadEntry(target['entry'], target->get('from_registry', false))
  endif
enddef
```

- **先清再发的原因**（评审 W4 纠正了依据）：真正会同步重入 `BusyClear()` 的是**主动 `RequestNew()` 被拒**——它用局部 id，错误响应落进 `HandleResponse` 的 `else` 分支 → `BusyClear()`。槽若还有东西就会再执行一次 → 再被拒 → 无限递归。（`LoadEntry` 失败走 `id_load` 分支，上一版已给它加了 `return`，不进 `BusyClear()`；但不清槽的话，下一轮结束会把失败的 load **再发一遍**。）先清空，两种情况都安全
- **`from_registry` 透传**（评审 W2 纠正）：无参 `!` 的目标来自登记表，它的失效处理**应该**走「失效条目降级」（load 失败清登记条目——spec 的既有语义）；带序号的来自列表，不清。所以槽里多存一个 `from_registry`，执行时原样交给 `LoadEntry`
- **不在这里调 `LoadLatest()` / `LoadByNumber()`**：那两个开头有 busy 守卫和「agent 未启动」提示，是为交互式调用设计的。自动执行时直接走底层的 `LoadEntry` / `RequestNew`

### D4：执行时的校验——只看 agent 在不在

- **`Running()` 为假 → 放弃并提示**。按理 `Stop()` 会清掉待切换（D6），所以这条只在极端时序下触发（轮次刚结束、用户恰好在这一瞬 `:AgentStop`）。保守处理：清槽 + 一行提示
- **不检查「目标会话是否还存在」**：交给 load 的响应——失败会打「session/load 失败」，用户看得到
- **不再过 busy 守卫**：此刻必然不忙（D2）

### D5：命令入口——`!` 的语义

| 命令 | 不忙 | 忙 + 不带 `!` | 忙 + `!` |
|---|---|---|---|
| `:AgentSessionLoad` | 立即恢复本目录最近的 | 「轮次进行中，稍后再试（加 `!` …）」 | 登记待切换（本目录最近的） |
| `:AgentSessionLoad 3` | 立即恢复第 3 个 | 同上 | 登记待切换（第 3 个的快照） |
| `:AgentSessionLoad cancel`（`!` 可有可无） | 取消待切换 | 取消待切换 | 取消待切换 |
| `:AgentSessionNew` | 立即新建 | 同上 | 登记待切换（新建） |

- **`!` 沿用 Vim 惯例**：「强制 / 跳过拦截」。用户被「稍后再试」拦住，加个 `!` 就行，不用记新命令
- **`!` 的解析（实测，2026-12-13）**：`<q-args>` **不含** `!`（`:AgentSessionLoad! 3` 的 `<q-args>` 是 `3`）；**`<bang>` 展开成字面的 `!` 或空串，不是 0 / 1**——`call F(<q-args>, <bang>)` 不带 `!` 时是 E119（少一个实参）、带 `!` 时是 E15（`call F(, !)` 非法表达式）。正确写法：
  ```vim
  command! -nargs=? -bang AgentSessionLoad call sessions.LoadDispatch(<q-args>, '<bang>' ==# '!' ? 1 : 0)
  ```
  传进去是 number（0 / 1）。这是项目里第一个带 `!` 的命令，没有先例可抄
- **取消是显式参数 `:AgentSessionLoad cancel`**（评审 B1）。**不能用「无参 `!` = 取消」**：它与「忙时无参 `!` 登记本目录最近的」自相矛盾，而且是个交互陷阱——忙时无参 `:AgentSessionLoad` 的提示说「加 `!` 可等本轮结束后自动切换」，用户照敲 `:AgentSessionLoad!` 却得到「没有待切换」。显式的 `cancel`：①无参 `!` 的语义与带序号的 `!` 连续——忙时登记、不忙时立即执行；②`cancel` 是以前不合法的参数（`LoadDispatch` 只接受空串与正整数），零冲突；③登记时的提示直接写出取消命令，可发现；④命令数仍是 30
- **无参 load 的目标取「设置时」的本目录最近一条**：`Latest()` 的结果存进快照。等待期间登记表变了也不影响（快照）
- **busy 时的提示加一句引导**：「轮次进行中，稍后再试（加 `!` 可等本轮结束后自动切换）」——让用户发现这个入口。只在 busy 分支加，不忙时的提示不变

### D6：清理——跟随 `ResetSessionState()`

`ResetSessionState()` 有 4 处调用（评审 N3 列全）：`Stop()`、握手的 `session/new` 响应、主动 `session/new` 响应、`HandleLoadResult()`。都是会话边界。待切换在那里一并清掉：

- **`Stop()`**：agent 都停了，切不了。清
- **用户主动 `:AgentStop` 是明确的「不玩了」**：清
- **自动恢复链**（无参 load 时 agent 没起 → 先启动 → 握手 → load）：那条链本身就是一个切换，不该再叠一个待切换。清
- **切换成功后**（`HandleLoadResult` / `session/new` 响应）：槽在 D3 已经清了，这里是防御
- **清理时刷新 statusline**（评审 W3）：`Stop()` 里 `ResetSessionState()` 在 `if busy` **之前**——若此时不忙（比如 150ms 出队窗口内 `:AgentStop`），`Stop()` 不会进 `if busy` 分支去 `NotifyBusyChanged()`，statusline 的 `⏳` 会留着。所以清理分支里自己调一次 `render.NotifyBusyChanged()`

### D7：可见性——聊天里一行 + statusline 一个标记

- **登记时**：`[SESS] ⏳ 轮次结束后切换到 <标题或 sessionId 前 8 位>（:AgentSessionLoad cancel 取消）`
- **取消时**：`[SESS] 已取消待切换`
- **执行时**：`[SESS] 轮次已结束，切换到 …`（D3）
- **statusline：忙的时候也要画 `⏳`**（评审 B3 纠正）。待切换**只能在忙时登记**——整个等待期间 `StatusLine()` 都走 busy 分支，只在空闲时画的话等待全程不可见（只在队列非空时的 150ms 间隙露一下脸）。所以两个分支的尾部都追加 ` ⏳`：
  ```vim
  export def StatusLine(): string
    var defer = session.HasDeferredSwitch() ? ' ⏳' : ''
    if session.IsBusy()
      return BUSY_FRAMES[...] .. ' agent working…' .. session.UsageBrief() .. defer
    endif
    return 'agent-shell' .. session.UsageBrief() .. defer
  enddef
  ```
- **登记时立刻重画**：`NotifyBusyChanged()` 在「忙且 timer 已在跑」时现在什么都不做，`⏳` 要等下一帧（≤120ms）。补的写法（复审 W2）——**先判窗口在不在，再分「起表 / 重画」**，不要直接加 `else`：
  ```vim
  if session.IsBusy()
    var w = bufwinnr(b)
    if w != -1
      if busy_timer == 0
        busy_timer = timer_start(120, ...)
      else
        win_execute(win_getid(w), 'redrawstatus')   # 与 BusyTeardown / Tick 同一写法
      endif
    endif
  else
    BusyTeardown()
  endif
  ```
  直接加 `else` 会误伤「忙但窗口没显示」（`bufwinnr(b) == -1`，headless 就是）；裸 `:redrawstatus` 在光标位于别的窗口时不重画聊天窗
- **执行 / 取消 / 清理时的消失**：都调 `NotifyBusyChanged()`，不忙时它走 `BusyTeardown()` → `redrawstatus`

## Risks / Trade-offs

- **`!` 的解析已实测**（见 D5）：`'<bang>' ==# '!' ? 1 : 0`，不能把 `<bang>` 直接当实参
- **`cancel` 先 `trim()` 再比**（复审 W1 实测）：`<q-args>` 会保留**尾部**空格（`:AgentSessionLoad cancel  ` 得 `'cancel  '`），前导空格被吃掉。不 trim 的话带尾空格的 `cancel` 会落到 `LoadByNumber(str2nr('cancel  '))` = `LoadByNumber(0)` →「序号无效」
- **`cancel` 先于 `force` 判断**：`:AgentSessionLoad! cancel` 也是取消——`cancel` 不依赖忙闲，`force` 无意义
- **`DequeueFire` 的三条 return 分支**（复审逐条核过）：①`!Running() || busy || empty(queue)` → 见 D2 的补调（仅 `!busy && !Running()`）；②「队首 sid != 当前会话」→ **在有待切换时不可达**——`session_id` 的 4 处运行时赋值（握手 / 主动 new / `HandleLoadResult` / `Stop`）都在同一函数内同步紧跟 `ResetSessionState()`，单线程下其间不会触发定时器，而那里会清待切换；③正常出队 → 开新一轮，那一轮结束回到 `BusyClear()`
- **`CancelTimeout`**（agent 不响应取消）：它**不**走 `BusyClear()`、保持 busy——所以不触发待切换。这是对的：轮次还在跑。用户此时想切，只能 `:AgentStop`（它会清掉待切换）
- **执行时的回放**：`LoadEntry` 会开回放抑制窗，与交互式 load 相同。无额外风险
- **重入的完整清单**（复审核过）：会再进 `BusyClear()` 的只有**主动 `RequestNew()` 的错误响应**（局部 id → 落 `else` 分支）——严格说是经 RPC 响应的异步重入，不是同步递归，但不清槽的话会「执行 → 被拒 → 下一轮结束又执行」地循环。`LoadEntry` 走 `id_load` 分支（有 `return`）、`EndReplaySuppression()` / `ReplayTimeout()` 都不进 `BusyClear()`。「先清槽」对清单里的每一项都足够
- **等待期间用户又发消息**：新一轮开始、结束，又进 `BusyClear()`，待切换还在——照常执行。符合「这轮结束后」的直觉（用户后来又发了一轮，那就再等这一轮）
- **statusline 的改动面**：`render.vim` 的 busy 区。改动小但要确认 timer 的起停不会泄漏
