# Proposal: fix-busy-and-ctx-anchors

## Why

两个独立缺陷，都是做「切换会话」（fix-session-switch）时评审顺带发现的，当时记入 Backlog 未修。现各用 mock 复现确认。

### A. 独立于轮次的请求失败时，误清进行中轮次的 busy

`HandleResponse` 的错误分支链末尾是 `BusyClear()`。`id == id_steer` 分支明确写了 `return  # 不走末尾 BusyClear`——转向那边修过；**模式、load、list 三处漏了**，打完日志就落到底部。

复现（mock）：

```
轮次挂起:          busy=true   pendingPerm=903
AgentMode reject_me → busy=false  pendingPerm=903    ← 模式被拒
load 的 error 到达 → busy=false  pendingPerm=903    ← 同一漏网点
接着 :AgentSessionLoad → 没被拦住                    ← busy 守卫失效
```

**后果比「显示不对」严重**：`BusyClear()` 不只清 busy——它还会 `EndStream`、清取消状态、清回显位、**触发队列出队**。一个与轮次无关的请求失败，会把进行中轮次的这些状态一并清掉。上一版（v0.4.0）真机验证的「轮次进行中不能切换会话」有了绕过的口子。

评审逐分支核对过的归属：

| 请求 | 失败意味着轮次结束？ | 处理 |
|---|---|---|
| `session/prompt`（含降级成 prompt 的转向） | **是** | 保留末尾 `BusyClear()` |
| `session/set_mode` / `session/load` / `session/list` | 否 | **加 `return`** |
| `_session/steering` | 否 | 已有 `return` |
| `initialize` / 握手 `session/new` | 否 | 握手期无轮次，不动 |
| 主动 `session/new` | 否 | 有 busy 守卫，轮次中到不了，不动 |

`id_load` 那条最现实：「load 未响应时发新消息」是上一版明确支持的场景——慢 load 随后回 error，会清掉**新轮次**的 busy。

### B. 流式块或工具块上方的待发区高度变化 → 它们的行号锚失步

`ContextChanged` 原地替换 `[CTX]` 块时只调 `input_lnum`。`render.vim` 还有**另外两个行号锚**没同步：

- `stream_lnum`：流式块的位置。失步后**后续 chunk 追加到错误的行**——变矮时直接写到分隔线上（`── input ──AFTER-CTX`）；变高 / 清空时写到别处
- `tool_blocks`：每个工具块摘要行的位置。失步后 `tool_call_update` / `MarkToolCall` 按旧行号 `setbufline` **原地覆盖**——实测把 `[CTX]   2. b.txt` 那一行改写成了 `▸ TOOL Edit x.txt: completed`，附件条目凭空消失，而真正的工具块还停在 `pending`

复现（Dispatch 直喂，修前）：

| 情形 | `[CTX]` 在流式块上方 | 后果 |
|---|---|---|
| 变矮（移除 1 项） | 分隔线被压坏 | 后续输出写到分隔线上 |
| 变高（加 1 项） | 分隔线完好 | 后续输出写错行 |
| 清空（3 → 0） | 分隔线完好 | 后续输出写错行 |
| 对照：`Log` 在流式块**下方**插 | 安全 | — |
| 对照：`[CTX]` 在流式块**下方**增删 | 安全 | — |
| 工具块：`[CTX]` 加 1 项 | 摘要行写错行 | **覆盖了一行附件条目** |

**真实触发路径**：agent 正在输出或调工具时，用 `:AgentContextAdd` 加一个附件、`:AgentContextRemove N` 删一个、或 `:AgentContextClear`——都是很自然的操作。

## What Changes

- **A**：`id_set_mode` / `id_load` / `id_list` 三个错误分支各加 `return`，与 `id_steer` 分支同构。独立于轮次的请求失败不碰轮次状态
- **B**：`ContextChanged` 原地替换时，`stream_lnum` 与 `tool_blocks` 里位于旧 `[CTX]` 块下方的行号，随 `len(rows) - old_h` 同步平移

## Non-Goals

- **给 `:AgentMode` 加 busy 守卫**：轮次进行中切模式是合法需求，由 agent 决定接受与否，客户端不该替它拦
- **重构成「`FirePrompt` 记下 prompt 的 id、`else` 据此判断」**：更彻底，但要改 `else` 分支的结构、给 `FirePrompt` 加状态，影响面大于收益。三个 `return` 覆盖了全部已知的独立请求
- **流式块 / 工具块在 `[CTX]` 块下方时的情形**：那时删插行不影响它们的位置（实测两个对照都安全）
- **`Log` / `LogLines` 的插入路径**：它们插在分隔线上方 = 流式块下方，不移动已有的块，实测安全

## Capabilities

**Modified**：
- `prod-features`——「权限模式查看与切换」：新增「切换被 agent 拒绝」「轮次进行中切换被拒不影响轮次」两个场景（原有 5 个保留）
- `chat-ui`——「流式消息拼接渲染」：新增「流式块上方的待发区变化后输出位置不变」场景（原有 5 个保留）
- `prod-features`——「待发上下文管理」：正文补一句「待发区高度变化时，位于其下方的流式块与工具块的位置随之同步」（场景不变，只改 requirement 正文）

## Impact

- **代码**：`session.vim` 三处 `return`；`render.vim` `ContextChanged` 一处偏移同步（两个锚）
- **测试**：A 缺「轮次进行中被拒 / load error 到达」的场景（现有 `AgentMode reject_me` 只在空闲态测）；B 需 Dispatch 直喂复现坏形状，且要覆盖工具块
- **风险**：B 的修法假设「同时只有一个流式块」、`tool_blocks` 的行号都是块首行——当前实现都成立。若日后做并行多会话（多个流式块），这段要跟着改成按会话查表
- **发版**：不在本次范围。留待下次发版时列为修复（起始版本需按「`git show` 输出先落变量再数」的规矩逐版本核实）
