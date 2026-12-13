# Design: fix-session-switch

## Context

事实基础（2026-12-12 / 13，真机 `t/probe_real_load.vim` + 最小复现，详见 proposal）：

- 「切换不重启进程」已是现状；「busy 中切换」已被 `sessions.vim` 的守卫拦住——本 change 都不碰
- **①**：pi-acp 的 `session/load` 响应 keys 为 `['configOptions','models','modes','_meta']`，**无 `sessionId`**；claude-agent-acp 的响应**带** `sessionId`
- **③**：两桥 load 成功后都回放整段历史。四次 load 的时序（行号相对 load 请求；**响应按 `id` 归属核对过**）：

  | | 回放位置 | `session/load` 响应 | 响应后第一条 update |
  |---|---|---|---|
  | claude #1 | +1, +2 | +3 | `available_commands_update`（+4） |
  | claude #2 | +1, +2 | +3 | `available_commands_update`（+4） |
  | pi #1 | +1, +2 | +3 | `available_commands_update`（+4） |
  | pi #2 | +4 … +9 | **+10** | `available_commands_update`（+11） |

  **四次全部一致：回放在请求之后、`session/load` 响应之前结束。** 这是 ACP 的正常时序——agent 处理 load 请求时先推历史、再回响应。

  > 勘误（评审 B1）：此前本表把 pi #2 的响应记在 +3，据此写下「回放跨在响应两侧、不能在收到响应时关窗」。**那是读错了**——+3 那条响应的 `id=8`，是**上一轮 `session/prompt` 的收尾**（旧轮次的 `stopReason`），不是 load 的响应；load（`id=9`）的响应在 +10。核对方法：按响应的 `id` 反查它属于哪个请求。
- **④**：`StreamChunk` 的续行 `appendbufline(b, stream_lnum + i - 1, segs[i])` 与循环体内的 `stream_lnum += 1` **重复计数**。一条含 ≥2 个换行的 chunk，第三段起就落到分隔线之下。最小复现（纯 `appendbufline`，不涉及会话）：`"A1\nA2\nA3"` → `[AI] A1 ¦ A2 ¦ [SEP] ¦ A3`。与切换无关，被回放暴露

## Goals / Non-Goals

**Goals**：pi 上切换生效；切换不刷屏、不重复；输入区结构在任何 chunk 序列下不被破坏。

**Non-Goals**：按 `sessionId` 过滤迟到 update（守卫已覆盖）；并行多会话；显示在别处产生的历史（用户选 A，放弃）。

## Decisions

### D1（①）：会话标识——响应优先，回退到请求

```
HandleLoadResult(result):
  var new_sid = r->get('sessionId', '')
  if type(new_sid) != v:t_string      # 评审 W2：JSON null → v:null，赋给 string 变量炸 E1012
    new_sid = ''
  endif
  if new_sid ==# ''
    new_sid = loading_entry->get('sessionId', '')   # 请求里发的就是它
  endif
  if new_sid ==# ''
    → 真的取不到（条目也没 id）：报错，会话保持不变
  session_id = new_sid
```

- **为什么回退是安全的**：`session/load` 请求的 `sessionId` 就是客户端要加载的会话；agent 接受了（没回 error），说明它加载的就是这个会话。响应里的 `sessionId` 与请求相同是常态（claude 实测 `S3 == S1`），pi 只是不回显
- **claude 的行为不变**：响应带 id 时仍用响应的——万一某桥 load 时会派生新 id（如 fork 语义），响应优先能兼容
- **判空要带类型检查**（评审 W2 实测）：`{sessionId: v:null}` 时 `->get('sessionId', '')` 返回 `v:null`，`new_sid ==# ''` 为假却不是字符串，直接赋给 `string` 变量报 **E1012**。仿照既有 `nextCursor` 的写法（`type(cursor) == v:t_string`）
- **删掉降级警告**「load 响应缺 sessionId（…id 显示沿用旧值）」：它把一个致命问题（切换没生效）说成了无害的显示差异
- **`loading_entry` 的生命周期**：现有代码在 `HandleLoadResult` 末尾清空，顺序是「取 id → 用 → 清」，本决策在清空之前取，不冲突。自动启动链（握手响应 → `LoadEntry(entry, true)`）必先设 `loading_entry`，取得到

### D2（③）：回放抑制窗口——发请求时开，收到 `session/load` 响应时关

```
LoadEntry():          suppressing_replay = true        # 发请求时开窗
HandleUpdate():
  if suppressing_replay && IsReplayKind(st)
    render.EndStream()
    return                                              # 回放：不渲染
  endif
  …原有渲染…
HandleLoadResult() / id_load 错误分支:  EndReplaySuppression()   # 关窗（停定时器）
```

- **窗口 = 「请求已发出」到「响应已到达」**。四次真机观测全部是回放在响应**之前**结束（见 Context 的勘误），所以响应就是回放的终点，不需要别的信号
- **为什么不用 `available_commands_update` 关窗**（评审 B1，推翻了初稿）：握手后的**自动恢复链**会在同一条 `session/new` 响应的处理里调 `LoadEntry` 开窗；而 agent 在握手后会紧接着推**握手会话的** `available_commands_update`（pi / claude / mock 的样本里都有）。用它关窗 = 那条握手的 commands_update 把刚开的窗立刻关掉，自动恢复链的回放抑制 **100% 失效**。按响应关窗没有这个竞态：握手的 commands_update 到达时 load 的响应还没回来
- **mock 的时序要改成和真实桥一致**（评审 B2 顺带）：现在 `handle_load` 是「先 `respond` 后推回放」——与真实桥**相反**。改成「先推回放、再 `respond`」，否则修好之后 mock 的回放反而落在窗口之外
- **`IsReplayKind(st)`：抑制哪些类型**——`user_message_chunk` / `agent_message_chunk` / `agent_thought_chunk` / `tool_call` / `tool_call_update` / `plan`：
  - **实现后真机复测（2026-12-13，claude + pi 各 19/19）**：回放里实际出现的是 `user_message_chunk` / `agent_message_chunk` / **`agent_thought_chunk`**（claude 的回放带思考块）。若按初稿只抑制前两种，claude 每次切换都会漏出 `[AI] …（思考中）` 残片。另：回放里的 `agent_message_chunk` 是**合并后的整条消息**（一条带大量换行），不是流式的几千条——这正是 ④ 的触发条件
  - `tool_call` / `tool_call_update` / `plan` 三种**仍未实证**：复测的会话都是纯问答，样本里没有工具调用，**不能据此说「回放里不会出现」**（评审 W1）。而真实会话的历史若含工具调用，回放时不抑制的后果比刷屏严重——`diff.OnToolEvent` 会把历史编辑重新入队待审查，`g:agent_shell_diff_auto=1` 时自动弹 vimdiff
  - **窗口是「请求到响应」这一小段，期间不可能有新轮次开始**（busy 守卫保证 load 时无轮次进行），所以窗口内的这几类只可能是回放，抑制是安全的
- **不抑制**：`usage_update`、`session_info_update`（带 title，要保留）、`available_commands_update`（要缓存命令表）及未知类型。它们照常走原有分支
- **被抑制时也要 `EndStream()`**：回放的 chunk 若夹在流式块中间到达（pi #2 的 +1、+2 就是旧流式块的尾巴），不收尾会让块悬挂。`render.EndStream()` 只做 `stream_lnum = 0`，幂等（评审 N1 确认）

### D3：窗口的兜底关闭——响应不来时不能一直开着

正常的关窗点是 **`session/load` 的响应**（成功走 `HandleLoadResult`，失败走 `HandleResponse` 的 `id == id_load` 错误分支）。窗口开着的期间到达的内容消息会被吞——所以「窗口一直开着」比「回放重复显示」危险得多，必须兜底。

**关窗点全集**（任一触发即关；`EndReplaySuppression()` 幂等，顺带停定时器）：

| # | 关窗点 | 覆盖的情形 |
|---|---|---|
| 1 | `HandleLoadResult` 开头 | load 成功——**主路径**。复审确认 `if id == id_load` 不校验 result 形状，`{}` / `v:null` 也进这里 |
| 2 | `HandleResponse` 的 `id == id_load` 错误分支 | load 失败（评审 B4：agent 不会为失败的 load 推任何后续消息，不关就悬挂） |
| 3 | `FirePrompt` / `FireSteer` / `HandleSteerResult`——**确认发出之后** | 用户已经在会话里说话。评审 W4：只加 `FirePrompt` 不够——空闲态转向走 `FireSteer`（native）或首探→`HandleSteerResult`，都不经过 `FirePrompt`，不补会把新一轮的回答吞掉 |
| 4 | `session/new` 的两个响应分支 | load 后立刻 `:AgentSessionNew` |
| 5 | `Stop()` | 停 agent，不留悬挂定时器 |
| 6 | **定时器兜底** | 响应永远不来（agent 挂了、请求丢失） |

- **开窗放在 `SendRaw` 成功之后**（复审建议）：`LoadEntry` 的顺序是 `EndReplaySuppression()`（停旧表）→ `SendRaw` → 成功才 `suppressing_replay = true` + 起定时器。`protocol.Send` 的 `ch_sendraw` 在桥猝死时可抛异常，这样抛异常时不会遗留挂窗。相应地 `SendRaw` 失败不再是关窗点（窗口没开）
- **定时器只兜「响应不来」这一种情形**（评审后简化：初稿让它兼管「回放比预期长」，按响应关窗后不再需要）。`g:agent_shell_replay_timeout`，默认 3000ms，**每次开窗时读取**（不做模块级缓存——测试要能调小）；未定义用 `exists()` 判默认，vim9 下直接读未定义的 `g:` 报 E121
- **超时提示是中性文案，走 `[SESS]`**（复审 CONCERN）：load 成功但响应慢于 3 秒时，用户会先看到这条、再看到「已恢复会话」。写成报错会让人以为加载失败。文案：「会话加载响应较慢，已结束回放抑制」。真机复测时顺便核对大历史会话会不会误触 3000ms
- **回调形态**（评审 W3，对照既有 `dequeue_timer = timer_start(150, (t: number) => DequeueFire(t))` 与 `ClearCancelling()`）：`replay_timer = timer_start(timeout, (t: number) => ReplayTimeout(t))`；`ReplayTimeout(_: number)` 开头先 `replay_timer = 0`、再 `if !suppressing_replay | return | endif`——被别的关窗点抢先关掉时静默退出；`Stop()` 之后触发也安全（只读写 script-local 变量）。`EndReplaySuppression()` 的停表写法与 `ClearCancelling()` 一致（`if replay_timer != 0 | timer_stop(…) | replay_timer = 0`）
- **开窗前先关一次**：连续两次 `LoadEntry` 时，不先停掉前一个定时器会泄漏它
- **第 3 项放在「确认发出之后」**（评审 W4）：`FirePrompt` / `FireSteer` 里是 `if !SendRaw(…) return` 之后、`EchoUser` 之前。放在 `SendRaw` 之前的话，发送失败时窗口已关、剩余回放会显示，违背「没发出去就不改状态」。`HandleSteerResult` 本身不发送，关窗放函数开头；`startedNewTurn` 的时序成立——stdout 按行同步分发，关窗先于该轮的第一条 chunk
- **`ResetSessionState()` 不碰窗口**（见 D5）

### D4（④）：续行行号去掉重复计数

```vim
# 改前
appendbufline(b, stream_lnum + i - 1, segs[i])   # i=2 时多算了一格
stream_lnum += 1
input_lnum += 1

# 改后
stream_lnum += 1          # 先自增——现在指向「上一段所在的行」
input_lnum += 1
appendbufline(b, stream_lnum - 1, segs[i])   # 插在上一段之后
```

- **等价性**：`i=1` 时改前是 `appendbufline(stream_lnum)`、改后是 `appendbufline(自增后 - 1) = appendbufline(原 stream_lnum)`——相同。`i≥2` 时改后才是对的
- **`input_lnum` 的自增顺序无关**（它只用于 `LogLines` 的插入点和 `FollowTail`），但与 `stream_lnum` 放一起改，读起来一致
- **已验证的边界**（最小复刻 + 修法）：4 段、中间空行、以换行结尾、纯换行 ×2、收尾后开新块——`input_lnum` 每次都等于真实分隔线行号

### D5：关窗点与 `ResetSessionState()` 的分工

`ResetSessionState()` 被**三处**调用，语义各不相同：

| 调用点 | 语义 | 对回放窗口该做什么 |
|---|---|---|
| `HandleLoadResult` | load 成功 | **要关**（D3 第 1 项）——但由 `HandleLoadResult` 自己在**开头**显式关，不靠 `ResetSessionState` |
| `session/new` 响应（握手 + `:AgentSessionNew`） | 换到全新会话 | **要关**（D3 第 5 项）——同样显式加 |
| `Stop()` | 停 agent | **要关**（D3 第 6 项）——同样显式加 |

**`ResetSessionState()` 本身不碰窗口**：保持它是纯粹的「清队列 / 附件 / usage / 取消状态 / 回显位」。关窗一律由调用点显式负责——三个调用点**都要关**，写在一处本来也行，但上一个 change（fix-user-echo）刚为回显位定下「`Stop()` 靠其内部的 `ResetSessionState()` 清位，顺序是设计依赖」的契约；回放窗口还多带一个定时器，`Stop()` 里显式关窗并停表更清楚，不往 `ResetSessionState` 里塞第四种职责。

load 的完整时序：

```
LoadEntry         → EndReplaySuppression()（停旧表）→ SendRaw → 成功才开窗 + 起兜底定时器
回放 chunk 到达    → HandleUpdate 抑制（EndStream + return）
load 响应到达      → EndReplaySuppression()（关窗、停表）
                   → HandleLoadResult：取 id（响应优先/回退请求）→ ResetSessionState → 打「已恢复会话」
之后的一切         → 正常渲染
```

**握手后的自动恢复链**（`StartWithPendingLoad` → 握手 `session/new` 响应 → `LoadEntry(entry, true)`）：按响应关窗后**不再有竞态**——握手会话的 `available_commands_update` 可能在 `LoadEntry` 开窗之后才到达，但它**不是关窗信号**，照常渲染。这正是放弃「用 `available_commands_update` 关窗」的理由（D2）。握手分支里的显式关窗（第 5 项）要放在调 `LoadEntry` **之前**：先关掉上一个会话可能残留的窗，再由 `LoadEntry` 开新窗——`LoadEntry` 开头的 `EndReplaySuppression()` 保证了这个顺序即便颠倒也无害。

### D6：夹具——mock 的 load 要对齐真实桥的时序

**默认形态也要改**（评审 B2，推翻初稿的「默认不变」）：现在 `handle_load` 是「先 `respond`、后推一条 `agent_message_chunk`」——与真实桥**相反**（真实桥先回放、后响应）。不改的话，修好之后 mock 的那条「已恢复 mock 会话」落在窗口**之外**，照样显示，既测不到抑制、又让夹具与真实不符。

```
默认（改后）:  回放 1 条（"已恢复 mock 会话"）→ respond（带 sessionId）
MOCK_LOAD_SHAPE=pi:       响应不带 sessionId（keys 仅 modes / configOptions）
MOCK_LOAD_REPLAY=full:    回放 3 轮（user + 含 ≥2 个换行的 agent 消息）→ respond
MOCK_LOAD_TIMEOUT=1:      既不回放也不响应（模拟 load 请求丢失——测定时器兜底）
```

- **mock 是单线程顺序写 stdout**，先 `chunk()` 再 `respond()` 天然可模拟「回放在响应之前」。**不模拟**「回放在响应之后」——四次真机都没有这种时序，为一个不存在的形态留夹具没有意义
- **`full` 形态顺带覆盖 ④**：回放里的 agent 消息故意带 ≥2 个换行，正是触发旧 bug 的形状
- **`pi` + `full` = 真实 pi 的形态**：修复前这个组合下，切换不生效 **且** 分隔线被破坏
- **既有测试 `sess_load_success` 必须改**（评审 B2）：它死等「已恢复 mock 会话」并硬断言它出现——那行是回放，修复后被抑制。改为等「已恢复会话」、并断言「已恢复 mock 会话」**不**出现。这是 spec 语义的变更（回放不显示），不是回归

## Risks / Trade-offs

- **看不到别处产生的历史**（A 方案的代价，用户已选）：load 后聊天窗只有一行「已恢复会话」。agent 的上下文是完整的（它自己加载了历史），只是客户端不重显示
- **回放晚于 load 响应**：四次真机都没有这种时序。若某桥在响应**之后**才回放，窗口已关，回放照常显示——退化为「修复前」的行为（重复但不丢数据），**不会吞正常输出**。失败方向是安全的
- **定时器兜底误伤**：3 秒内 load 响应没回来、且用户已经在新会话里发了消息——发消息本身会关窗（D3 第 4 项），所以实际只剩「响应迟迟不来」这一种情形会等到超时。超时后若响应才到，回放会显示：同样退化为修复前，安全
- **抑制名单是推断的**（W1）：四次探针都是纯问答，回放里实际只见到 `user_message_chunk` / `agent_message_chunk`。`tool_call` 等四类是按「窗口内只可能是回放」推出来的——依据是 busy 守卫保证 load 时无轮次进行。**未实证**，真机复测（tasks 6.3）要专门 load 一个含工具调用的会话来确认
- **④ 改动触及流式渲染核心**：`MOCK_STREAM_MODE=token` 每个chunk 无换行，走 `i == 0` 分支，不受影响。**修复前 `input_lnum` 是虚高的**（评审 N4 实测：三段 chunk 时 `input_lnum=35` 而真实分隔线 34），修复后两者相等——`FollowTail(input_lnum + 1)` 的目标因此更准，既有尾部跟随断言应保持通过；`t/test_scroll_follow.vim:74` 此前一直在悄悄触发这个 bug，修复后那条断言的输入区读数可能变化，实现期要盯着
- **`ContextChanged` 与流式块的既有摩擦**（评审 W6，非本 change 引入）：流式块开着时若 `[CTX]` 区在其上方原地增删，只更新了 `input_lnum` 没同步 `stream_lnum`，块行号会偏移。**本 change 不修**（范围外），记入 backlog；④ 修的是「续行重复计数」这个独立的根因
- **`id == id_set_mode` 错误分支缺 `return`**（评审 W6 顺带发现，非本 change 引入）：`:AgentMode` 被拒时会落到底部的 `BusyClear()`，误清进行中轮次的 `busy`，之后用户可绕过守卫执行 load。**独立的既有缺陷**，记入 backlog 单独修
