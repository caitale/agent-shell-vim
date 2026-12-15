# acp-session Specification

## Purpose
TBD - created by archiving change add-plugin-skeleton. Update Purpose after archive.

## Requirements

### Requirement: ACP 握手序列

启动 agent 后客户端自动完成 initialize → session/new 握手：initialize 声明客户端能力（无 fs 读写、无 terminal）；session/new 携带 cwd 与空的 mcpServers 数组（真实适配器 zod 校验必需）。握手各阶段的结果反映在聊天 buffer。

#### Scenario: 完整握手

- **WHEN** 执行 `:AgentStart <preset>` 且 agent 可用
- **THEN** 自动发出 initialize 与 session/new，会话建立后 sessionId 被保存并呈现给用户

#### Scenario: session/new 被拒绝

- **WHEN** agent 对 session/new 返回错误（如缺 mcpServers 被校验拒绝）
- **THEN** 错误呈现给用户，不进入可用会话状态

### Requirement: 轮次与 stopReason 语义

每次用户 prompt 触发一个轮次；轮次结束的语义状态（进行中 / 已结束 / 结束原因）对用户可见：轮次期间呈现进行中指示（见 chat-ui「busy 状态指示」），轮次结束时 prompt 响应的 stopReason 呈现给用户（end_turn 正常结束 / refusal 权限拒绝等）。轮次期间到达的 session/update 事件流式渲染，不等待轮次结束才显示。

#### Scenario: 正常轮次

- **WHEN** 发送 prompt 且 agent 正常完成
- **THEN** 流式内容逐步呈现且轮次期间有进行中指示，最终呈现 stopReason=end_turn 且指示移除

#### Scenario: 拒绝轮次

- **WHEN** 权限请求被用户拒绝
- **THEN** agent 中止任务，呈现 stopReason=refusal，进行中指示移除

#### Scenario: 轮次错误终止可见

- **WHEN** prompt 请求返回 JSON-RPC 错误（agent 异常等）
- **THEN** 错误呈现给用户，进行中指示移除，不遗留"进行中"的假状态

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

### Requirement: 权限请求审批

agent 反向发起 session/request_permission 时，插件呈现请求与各选项的名称（选项的文本标签，agent 未提供时为选项 id），用户可用两个命令（或聊天窗口内的 y / n 键）答复允许/拒绝。**允许与拒绝按选项的 kind 判定**：分别回发请求中第一个允许类 / 第一个拒绝类选项的 optionId——回发的 optionId 必须是请求里真实存在的，不以任何预设值代替。请求里没有对应类别的选项时提示且不发送。无挂起权限时答复给出提示且不发消息。同一时刻只跟踪一个挂起的权限请求；是否有挂起不取决于请求 id 的取值（id 为 0 亦是有效请求）。

#### Scenario: 允许

- **WHEN** 权限请求到达后用户答复允许
- **THEN** 对应 optionId 的选择被回发，agent 继续执行，聊天 buffer 记录答复

#### Scenario: 拒绝

- **WHEN** 用户答复拒绝
- **THEN** 拒绝选项被回发，轮次以 refusal 结束

#### Scenario: 无挂起请求时误触

- **WHEN** 没有挂起的权限请求，用户执行答复命令
- **THEN** 提示当前无挂起请求，不向 agent 发送任何消息

#### Scenario: 选项 id 非标准时正确答复

- **WHEN** 权限请求的选项 id 不是预设值（如 optionId 为 `allow-once`、kind 为 `allow_once`）
- **THEN** 答复允许时回发的是请求里的 `allow-once`，agent 据此继续执行

#### Scenario: 请求里没有对应类别

- **WHEN** 权限请求的选项里没有拒绝类（如全是允许类的多选项）
- **THEN** 答复拒绝时提示请求里没有该类选项，不向 agent 发送任何消息

#### Scenario: 请求 id 为 0

- **WHEN** agent 发来的权限请求 id 为 0（如 claude-agent-acp 的首个权限请求）
- **THEN** 插件视其为有效挂起，答复正常回发（响应 id 为 0），不提示「无挂起」

#### Scenario: 选项名称的来源

- **WHEN** 权限请求的选项携带文本标签（`name`，或 mock 形态的 `text`）
- **THEN** 聊天 buffer 的权限行显示该标签；未携带时显示选项 id

### Requirement: 轮次取消

轮次进行中用户可取消当前轮次：发送 `session/cancel` 通知，agent 停止后原 prompt 请求以 stopReason=cancelled 收尾。取消不终止 agent 进程与会话——会话保持可用，后续可继续发送。取消不是即时生效：发出请求到 agent 实际停止之间轮次仍视为进行中（busy 指示保持），轮次状态在 stopReason 到达时清除。

取消时若存在挂起的权限请求，该请求以 cancelled 结果一并答复（规范要求），不残留等待。

#### Scenario: 轮次进行中取消

- **WHEN** 轮次进行中（busy）用户执行取消
- **THEN** 发送取消通知，轮次以 stopReason=cancelled 结束，busy 指示清除，会话仍可用（可继续发送下一条 prompt）

#### Scenario: 空闲时取消

- **WHEN** 无进行中的轮次时用户执行取消
- **THEN** 提示当前没有进行中的轮次，不发送任何消息

#### Scenario: 权限挂起态取消

- **WHEN** 轮次因权限请求挂起（等待用户 y/n）时用户执行取消
- **THEN** 挂起的权限请求以 cancelled 结果答复，轮次以 stopReason=cancelled 结束

#### Scenario: 重复取消

- **WHEN** 已发出取消请求且 agent 尚未停止时用户再次执行取消
- **THEN** 不重复发送取消通知（进行中的取消请求保持唯一）

#### Scenario: 取消超时

- **WHEN** 取消请求发出后 agent 在超时时间内未停止
- **THEN** 提示用户 agent 未响应取消且可重试或强制停止，取消请求的防重复状态解除（用户可再次发出取消），不自动终止 agent

#### Scenario: 轮次以错误收尾

- **WHEN** 取消请求发出后，轮次以错误响应（而非 stopReason）收尾
- **THEN** 轮次视为已结束，busy 指示清除，取消状态清除；下一轮次的 stopReason 按其真实原因呈现（不误标为已取消）

#### Scenario: 取消后尾部更新

- **WHEN** 取消请求发出后 agent 在停止前仍推送若干 session/update
- **THEN** 这些更新照常渲染，随后轮次以 stopReason=cancelled 收尾，无报错

### Requirement: 取消与转向交叉

取消请求发出后到达的 steering 响应不改变轮次状态；由取消导致的 steering 错误不计入能力探测的失败计数（不触发 steering 能力假降级）。

#### Scenario: 取消期间转向错误不降级

- **WHEN** 取消请求已发出，在途的 steering 请求返回错误
- **THEN** 错误照常呈现，steering 能力探测的失败计数不增加
