## MODIFIED Requirements

### Requirement: 会话恢复加载

用户可从列表（或本地登记表）选择一个会话恢复：插件向当前 agent 发送 session/load（携带目标 sessionId 与其原始 cwd）。加载成功后当前会话标识替换为加载的会话——标识取自响应的 `sessionId`，响应未携带时取**请求中**的 `sessionId`（客户端自己发出的请求，即是要加载的会话）。聊天 buffer 记录恢复来源（标题 + sessionId），后续 prompt 在恢复的会话上下文中进行。加载失败（会话不存在 / agent 拒绝）呈现错误并保持当前会话不变。

agent 在处理加载请求时重推的会话历史（回放）不在聊天 buffer 中重复呈现——客户端已有的记录即为准。回放呈现的抑制在加载请求发出时开始，到 session/load 的响应到达时结束（成功或失败皆然）；响应迟迟不到时由超时兜底结束，用户在会话中发出新消息也提前结束。抑制作用于内容类更新（用户消息、agent 消息、思考、工具调用、计划）；usage、会话信息、可用命令等更新照常处理。

#### Scenario: 从列表加载

- **WHEN** 列表已渲染，执行 `:AgentSessionLoad 2`
- **THEN** 发送 session/load（第 2 项的 sessionId 与 cwd），成功后当前 sessionId 更新且聊天 buffer 记录恢复来源

#### Scenario: 响应未携带会话标识

- **WHEN** session/load 成功但响应不含 `sessionId`（如 pi-acp）
- **THEN** 当前会话标识更新为请求中的 sessionId，后续 prompt 携带该标识；不出现「响应缺 sessionId」类警告

#### Scenario: 响应携带会话标识

- **WHEN** session/load 成功且响应含 `sessionId`
- **THEN** 当前会话标识取响应中的值

#### Scenario: 加载失败保持现状

- **WHEN** session/load 返回错误（如会话 ID 不存在）
- **THEN** 错误呈现，当前会话与后续可用性不变；回放抑制随即结束，不悬挂

#### Scenario: 历史回放不重复呈现

- **WHEN** 加载请求发出后、响应到达前，agent 重推该会话的历史消息（含多行正文的用户消息与 agent 消息）
- **THEN** 这些重推的消息不在聊天 buffer 中呈现；「已恢复会话」记录恰显示一次

#### Scenario: 加载后的命令更新照常处理

- **WHEN** session/load 的响应到达后 agent 推送 available_commands_update
- **THEN** 该更新照常呈现并更新可用命令（它是普通更新，不是抑制的开关）

#### Scenario: 自动恢复链的回放同样不呈现

- **WHEN** agent 未运行时执行无参 `:AgentSessionLoad`，按登记自动启动并在握手后加载登记会话
- **THEN** 握手会话的 available_commands_update 不会提前结束抑制；登记会话的历史回放同样不在聊天 buffer 中呈现

#### Scenario: 回放抑制超时结束

- **WHEN** session/load 请求发出后响应迟迟未到，超过回放抑制超时时间
- **THEN** 抑制结束并提示；之后的 agent 消息照常呈现

#### Scenario: 加载后发送消息结束抑制

- **WHEN** 回放抑制仍在进行时用户发送消息或转向消息（经确认发出）
- **THEN** 抑制结束，该消息的回显与 agent 的回答照常呈现

#### Scenario: 新建会话结束回放抑制

- **WHEN** 回放抑制仍在进行时新建会话
- **THEN** 抑制结束，无悬挂的回放抑制

#### Scenario: 序号无效提示

- **WHEN** 执行 `:AgentSessionLoad 99`（列表无此项）
- **THEN** 提示序号无效并列出可选范围，不发送 RPC

#### Scenario: 带参加载时 agent 未启动

- **WHEN** 执行 `:AgentSessionLoad 2` 而 agent 未启动
- **THEN** 提示先启动 agent（或使用无参形式自动恢复），不发送 RPC

#### Scenario: 轮次进行中拒绝切换

- **WHEN** 轮次进行中（busy）执行 load/list/new 任一命令
- **THEN** 提示轮次进行中，不发送 RPC
