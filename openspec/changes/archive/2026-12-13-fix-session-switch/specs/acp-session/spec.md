## MODIFIED Requirements

### Requirement: wire format 判别

session/update 事件的解析以 `params.update.sessionUpdate` 为判别字段（对拍真实适配器实证）；未知 update 类型不报错、静默跳过或以提示呈现，保证对新 agent 的前向兼容。加载会话期间 agent 重推的历史内容消息不呈现——规则见「会话恢复加载」的回放抑制。

#### Scenario: 已知类型渲染

- **WHEN** 收到 agent_message_chunk / tool_call / plan 类型的 update，或收到**未被本地回显覆盖**的 user_message_chunk（当前轮次尚未本地回显，或无轮次进行）
- **THEN** 各自在聊天 buffer 呈现对应内容

#### Scenario: 已本地回显的轮内推回不重复呈现

- **WHEN** 当前轮次的用户消息已由客户端本地回显，随后收到 agent 推来的 user_message_chunk
- **THEN** 该 update 被静默跳过（不抛错、不中断），聊天不出现重复的用户消息行

#### Scenario: 加载会话期间的历史回放不呈现

- **WHEN** session/load 请求已发出、响应尚未到达期间，收到 agent 重推的历史内容消息（user_message_chunk / agent_message_chunk / agent_thought_chunk / tool_call / tool_call_update / plan）
- **THEN** 这些 update 被静默跳过（不抛错、不中断）；usage_update、session_info_update、available_commands_update 及未知类型照常处理

#### Scenario: 未知类型容错

- **WHEN** 收到插件未实现渲染的 update 类型（即内置渲染表之外的 sessionUpdate 值，如协议未来新增的 `future_tool_call_update`）
- **THEN** 不抛错、不中断，轮次继续
