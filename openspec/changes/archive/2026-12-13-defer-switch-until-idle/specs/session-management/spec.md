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

- **WHEN** 轮次进行中（busy）执行 `:AgentSessionList`，或执行不带 `!` 的 `:AgentSessionLoad` / `:AgentSessionNew`
- **THEN** 提示轮次进行中，不发送 RPC；对 load / new 的提示同时告知可加 `!` 登记待切换，对 list 的提示不含此项（列表命令没有 `!`）

## ADDED Requirements

### Requirement: 轮次结束后自动切换

轮次进行中时切换会话（load / new）默认被拒绝，以保护进行中的轮次。带 `!` 执行时改为登记一个「待切换」：不立即发送 RPC，呈现「轮次结束后切换到 <目标>」的提示；该轮次以任意方式结束（正常完成、取消、出错）后自动执行。待切换排在本地队列中尚未发出的消息之后——那些消息依序全部跑完后才切换。待切换的目标在登记时取快照，不随之后的列表刷新而变；再次登记以最后一次为准。不带 `!` 的同一命令在空闲时行为不变；带 `!` 的命令在空闲时与不带 `!` 相同，立即执行。取消待切换用 `:AgentSessionLoad cancel`——无论待切换是由 load 还是 new 登记的，忙时与空闲时都可执行，带不带 `!` 效果相同。执行前重新校验 agent 仍在运行，已停止则放弃并提示。`:AgentStop` 清除待切换。等待期间聊天中有登记提示，窗口状态栏显示等待标记——轮次进行中时也显示。列表命令是只读的，不提供 `!`。

#### Scenario: 轮次结束后自动切换

- **WHEN** 轮次进行中执行 `:AgentSessionLoad!` / `:AgentSessionLoad! N` / `:AgentSessionNew!`
- **THEN** 呈现「轮次结束后切换到 <目标>」的提示，不立即发送 RPC；该轮次以任意方式结束（正常完成、取消、出错）后自动执行切换

#### Scenario: 待切换排在排队消息之后

- **WHEN** 轮次进行中、本地队列里有尚未发出的消息，此时登记待切换
- **THEN** 队列里的消息依序全部发出并各自跑完后才执行切换；切换不在两条排队消息之间插入

#### Scenario: 目标取登记时的快照

- **WHEN** 以列表序号登记待切换后，该序号对应的会话因列表刷新而变成另一个
- **THEN** 轮次结束后切换到的仍是登记时那一项的会话

#### Scenario: 再次登记覆盖前次

- **WHEN** 已有待切换，又以另一个目标登记
- **THEN** 只保留最后一次的目标

#### Scenario: 取消待切换

- **WHEN** 已有待切换（由 load 或 new 登记），执行 `:AgentSessionLoad cancel`（忙时或空闲，带不带 `!` 皆可）
- **THEN** 待切换清除并提示已取消，此后的轮次结束不再触发切换；没有待切换时执行它，提示没有待切换，不发送 RPC

#### Scenario: 停止 agent 清除待切换

- **WHEN** 已有待切换，执行 `:AgentStop`
- **THEN** 待切换清除并提示，状态栏的等待标记消失

#### Scenario: 执行前 agent 已停止

- **WHEN** 待切换触发时 agent 已不在运行
- **THEN** 放弃切换并提示，不发送 RPC

#### Scenario: 不忙时带 `!` 立即执行

- **WHEN** 轮次未进行时执行带 `!` 的切换命令
- **THEN** 与不带 `!` 相同，立即切换，不登记待切换

#### Scenario: 等待期间状态栏可见

- **WHEN** 已有待切换
- **THEN** 聊天窗口的状态栏显示等待标记，轮次进行中与空闲时都显示；待切换清除后标记消失
