## MODIFIED Requirements

### Requirement: 中途转向发送

轮次进行中用户可发送转向消息（不取消当前轮次）：输入区 `<M-CR>`（normal 与 insert 模式）或 `:AgentSteer <text>` 将内容经 steering 通道发出。转向消息不进入客户端队列（区别于普通 prompt 的排队语义）。空闲（非 busy）时发送转向消息走普通 prompt 路径并提示。

#### Scenario: 轮次中转向（native）

- **WHEN** 轮次进行中按 `<M-CR>` 发送转向消息且 agent 支持 steering
- **THEN** 消息经 `_session/steering` 发出，聊天呈现转向已发出与 agent 返回的结果（injected/startedNewTurn）

#### Scenario: 空闲时转向（native 走 steering 通道）

- **WHEN** 非 busy 状态且能力为 native（已知或探测成功）时按 `<M-CR>` 发送
- **THEN** 仍经 `_session/steering` 发出（桥按 startedNewTurn 语义自起轮次——实测已验证）

#### Scenario: 空闲时首探

- **WHEN** 非 busy 状态且能力未知时按 `<M-CR>` 发送
- **THEN** 发送 `_session/steering` 探测（探测成功即按 native 流程呈现 outcome；-32601 则降级为 queued 并按排队语义重发本次内容）

#### Scenario: 空闲时排队语义

- **WHEN** 非 busy 状态且能力为 queued 时按 `<M-CR>` 发送
- **THEN** 内容按普通 prompt 发送并提示

#### Scenario: 转向不排队

- **WHEN** 客户端队列非空且轮次进行中发送转向消息
- **THEN** 转向消息立即直发（不经队列），队列内容与顺序不变

#### Scenario: 转向消息本地回显

- **WHEN** 转向消息被成功发出（native 直发，或首探成功，或降级为 queued 后经普通 prompt 发出）
- **THEN** 聊天以可区分样式本地回显用户原文（`[你·STEER]`），每轮恰一条；只回显用户文字，不显示随行携带的附件正文。回显时机是消息确认发出之后——被拒绝或探测失败时不回显

#### Scenario: 空输入转向拒绝

- **WHEN** 输入区为空且无挂起附件时按转向键
- **THEN** 提示输入区为空，不发送
