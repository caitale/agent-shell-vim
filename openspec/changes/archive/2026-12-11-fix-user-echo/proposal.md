# Proposal

## Why

用真实 agent（claude-agent-acp、pi-acp）聊天时，**自己发的消息在聊天窗里不显示**——聊天记录里只有 AI 的回答，翻记录看不到自己问过什么。v0.3.0 发布前的真实 agent 冒烟发现，已记入 README Roadmap「已知缺陷」，用户明确要求跟进。

根因：插件渲染 `[你] …` **完全依赖 agent 推回 `user_message_chunk`**（`render.vim` 的 `Update()`），发送时自己从不回显。而两个真实桥在任何路径上都不推这个更新。测试一直全绿是因为 mock 会推——**现有测试里没有任何一条断言检查过 `[你]` 行**，用户消息回显从未被覆盖。

证据（2026-12-09/11 核对）：

| 来源 | `user_message_chunk` |
|---|---|
| 真实 claude 冒烟聊天记录 | 0 行 |
| 真实 pi 冒烟聊天记录 | 0 行 |
| `t/replay/claude-full.jsonl`（真实录制） | 0 行 |
| `t/replay/pi-queued.jsonl`（真实录制，服务端排队场景） | 0 行 |
| mock `t/mock_agent.py` | 3 处会推 |

协议层面（agentclientprotocol.com/protocol/prompt-turn）：`user_message_chunk` 只是 `session/update` 的一种变体（"A streamed chunk of a user message"），**没有任何 MUST/SHOULD 要求 agent 每轮推送**——桥不推是合规的，客户端不能依赖它。同一页还写明 "Session updates are not limited to active prompt turns … replay user and Agent messages when loading a session"——该更新另有合法用途：**加载会话时回放历史**。

## What Changes

- **发送时本地回显用户消息**：普通 prompt（输入区 `<CR>` / `:AgentSend`）发出后立即以 `[你] …` 呈现，不再依赖 agent 推回
- **对会推回的桥按轮次去重**：本地已回显的那一轮里，agent 随后推来的 `user_message_chunk` 不重复显示。去重靠「本轮已本地回显」的轮次状态，**不做文本比对**（多行、带附件时不可靠）
- **去重窗口不覆盖会话加载**：轮次未进行时到达的 `user_message_chunk`（如加载会话的历史回放）照常显示——否则会吞掉历史
- **steering queued 路径补回显**：现在不回显，依据是「由 agent 回推」——真实流量证明 pi 不推，该依据不成立
- **连带更正**：
  - steering spec「转向消息本地回显」场景里的错误事实陈述
  - acp-session spec「已知类型渲染」场景说所有 `user_message_chunk` 都呈现，与去重直接矛盾——限定为「未被本地回显覆盖的」
  - **两条**既有测试断言把错误行为当正确行为保护着，需反转：`t/test_steer_modes.vim` 的「queued 不回显」、`t/test_protocol_session.vim` 的「多行消息挤成一行显示」

## Capabilities

**Modified**：
- `chat-ui`——新增「用户消息本地回显」「入队消息的回显时机」「推回去重」三个 requirement
- `steering`——「转向消息本地回显」场景更正：queued 路径同样本地回显
- `acp-session`——「已知类型渲染」场景限定：已本地回显的轮内推回不重复呈现

## Impact

- **代码**：`session.vim`（轮次回显状态：置位/清除；各发送路径调用回显）；`render.vim`（`Update()` 的 `user_message_chunk` 分支按状态决定是否显示；回显函数支持多行）
- **夹具**：mock 新增 `MOCK_NO_USER_ECHO=1`——模拟真实桥形态（不推 `user_message_chunk`）。现有三处推送保留并受该开关控制，两种桥形态都可测
- **测试**：既有断言 `test_steer_modes.vim` 的「queued 不回显」需反转；补「每轮恰有一条 `[你]` 行」的断言（此前从未覆盖）
- **风险**：
  - **去重窗口的时序判定**：`session/update` 的 params 没有任何字段能关联到具体 prompt 请求（只有 `sessionId`；`messageId` 可选且标识消息而非轮次）。只能靠「轮次进行中」推断归属——轮次结束之后才到达的迟到 chunk 会落在窗口外照常显示
  - **`Stop()` 路径的清位依赖调用顺序**：`Stop()` 不经 `BusyClear`，靠其内部先调 `ResetSessionState()` 清位；顺序不能调换（design D3）
  - **桥自起轮次（`startedNewTurn`）没有 stopReason 保证**：会推的桥上该轮内推回的用户消息会被吞，直到用户 `Stop()`。真实两桥不推，无影响
  - **未实证项**：真实桥对**带图片的 prompt** 推不推 `user_message_chunk`——现有真实样本的 prompt 全是纯 text，没有证据。mock 的图片占位推送保持原样、不受新开关控制，不假装模拟真实
