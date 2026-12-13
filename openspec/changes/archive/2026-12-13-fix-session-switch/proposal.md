# Proposal: fix-session-switch

## Why

用户要的是「切换会话时不丢当前会话」（Backlog 第一项「后台保活多会话」）。动手前对着代码与真实 agent 核实，范围与 Backlog 的描述不同，如实记录：

**「切换会话不重启进程」已经是现状。** `LoadEntry` / `RequestNew` 都在同一进程内发 `session/load` / `session/new`；`Stop()` 全库只有两个调用点（`:AgentStop`、`AgentPick` 换 agent）。M3 时就做好了——Backlog 里「切换会话会先停掉 agent、正在进行的回答就丢了」是没核实过的错误描述。

**「轮次进行中切换导致旧输出串入」真实用户遇不到。** spec `session-management` 早有「轮次进行中拒绝切换」，`sessions.vim` 四处 busy 守卫已实现并有测试钉住。真机探针测到的 3478 条串入，是探针直调底层 `LoadEntry()` 绕过了守卫。

剩下两个**真实缺陷**，都是真机实证（`t/probe_real_load.vim`，2026-12-12，claude-agent-acp v0.110.1 + pi-acp v0.4.0）：

| # | 缺陷 | 触发条件 | 证据 |
|---|---|---|---|
| ① | **pi 上切换会话没有生效** | 空闲时切换即触发（守卫不拦） | pi 的 load 响应不带 `sessionId`；客户端 id 不更新 → 之后 5 个 prompt 里本应发给会话 1 的 2 个仍带会话 2 的 id → agent 回答「你没有给过我任何暗号」。claude 的 load 响应带 `sessionId`，正常 |
| ③ | **load 成功后回放整段历史，与已有记录重复** | 任何 agent、任何切换 | 两个桥都回放（协议明示为合法用途：replay user and Agent messages when loading a session）；pi 把整篇故事一次性推回 |

另有一个**独立渲染缺陷**在调查中复现，与切换无关但同类路径，一并修：

| # | 缺陷 | 触发条件 | 证据 |
|---|---|---|---|
| ④ | **输入区分隔线与正文粘连、消息续行掉进输入区** | **任何含 ≥2 个换行的 chunk**——第三段起就落到分隔线之下 | 最小复现（纯 `appendbufline`）：`"A1\nA2\nA3"` → `[AI] A1 ¦ A2 ¦ [SEP] ¦ A3`。与切换无关，被回放暴露（pi 把整篇故事一次性推回）。token 级流式每个 chunk 无换行，所以平时少见 |

## What Changes

- **① load 的会话标识回退到请求**：响应带 `sessionId` 用响应的（claude）；不带时用**请求里的** `sessionId`（pi）。客户端自己发的请求，知道要加载谁。去掉此前「load 响应缺 sessionId」的降级警告——它掩盖了切换没生效
- **③ 历史回放不显示**（用户选定 A）：agent 处理 load 请求时重推的历史不再渲染进聊天窗。抑制窗口 = 「请求发出」到「响应到达」。聊天窗里已有的记录即为准，切换只打一行「已恢复会话」
  - 取舍：看不到该会话在别处（如终端里）产生的历史。换来窗口不刷屏、不重复
- **④ 流式续行的行号去掉重复计数**：`StreamChunk` 续行循环里 `stream_lnum + i - 1` 与 `stream_lnum += 1` 重复计数。改为先自增再 `appendbufline(b, stream_lnum - 1, …)`
- **连带更正**：上一个 change（fix-user-echo）在 `chat-ui`「推回去重」与 `acp-session`「已知类型渲染」里写的例外「如加载会话时 agent 回放历史，照常显示」——与本 change 直接矛盾，收回

## Non-Goals

- **按 `sessionId` 过滤迟到的 update**：防的是 busy 中切换，已被守卫拦住。claude 的 update 确实带正确的 `sessionId`（真机实证），留作日后并行多会话的依据
- **并行多会话**（多个会话同时跑）：需要把插件从单 agent 重构成多 agent，另立项
- **`ContextChanged` 与流式块的既有摩擦**（评审 W6 发现）：流式块开着时 `[CTX]` 区在其上方增删会让 `stream_lnum` 偏移。独立缺陷，记入 backlog
- **`id == id_set_mode` 错误分支缺 `return`**（评审 W6 发现）：`:AgentMode` 被拒会误清进行中轮次的 `busy`。独立缺陷，记入 backlog

## Capabilities

**Modified**：
- `session-management`——「会话恢复加载」：会话标识的来源明确为「响应优先、回退请求」；新增回放抑制的一组场景（不呈现、响应结束、超时兜底、发消息结束、自动恢复链）
- `chat-ui`——「流式消息拼接渲染」：新增「chunk 含多个换行」「流式块被打断后重新开块」；「推回去重」：移除「加载会话时的历史回放」例外
- `acp-session`——「wire format 判别」：「已知类型渲染」移除同一例外，新增「加载会话期间的历史回放不呈现」

## Impact

- **代码**：`session.vim`（`HandleLoadResult` 取 id；回放抑制的状态、开窗、关窗点全集、定时器）；`render.vim`（`StreamChunk` 续行行号）
- **夹具**：mock 的 `handle_load` 要改成「先回放、后响应」对齐真实桥（现在相反）；新增 `MOCK_LOAD_SHAPE=pi` / `MOCK_LOAD_REPLAY=full` / `MOCK_LOAD_TIMEOUT=1`
- **既有测试**：`sess_load_success` 必须改——它断言 mock 的回放文本「已恢复 mock 会话」出现，修复后回放被抑制。这是 spec 语义的变更，不是回归
- **风险**：
  - **回放窗口怎么关**：协议没有「回放结束」的标记。四次真机 load（claude ×2、pi ×2）按响应 `id` 归属核对：**回放全部在请求之后、`session/load` 响应之前结束**（agent 处理 load 时先推历史再回响应）。所以响应就是回放的终点
    - 初稿想用 `available_commands_update` 关窗，评审指出致命竞态：握手后的自动恢复链在同一响应处理里开窗，而握手会话的 `available_commands_update` 会紧跟着到达、把刚开的窗关掉——自动恢复链的抑制 100% 失效。已改为按响应关窗
    - 若某桥在响应**之后**才回放，窗口已关、回放照常显示：退化为修复前（重复但不丢数据），失败方向安全
  - **抑制名单部分是推断**：四次探针都是纯问答，回放里实际只见到两种内容块。`tool_call` 等四类是按「窗口内只可能是回放」推出来的（busy 守卫保证 load 时无轮次）。**未实证**，真机复测要 load 一个含工具调用的会话
  - **pi 在 ① 修好之后的行为未验证**：此前 pi 上切换从未生效，修好后的回放时序要真机复测
  - **④ 修复前 `input_lnum` 是虚高的**（评审实测）：修复后与真实分隔线行号一致，`FollowTail` 目标更准。`t/test_scroll_follow.vim` 有一条断言此前一直在悄悄触发该 bug，实现期要盯着它的读数变化
