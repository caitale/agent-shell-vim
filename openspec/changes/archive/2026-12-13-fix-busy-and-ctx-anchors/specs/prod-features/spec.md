## MODIFIED Requirements

### Requirement: 权限模式查看与切换

用户可查看 agent 支持的权限模式列表（含当前模式）并切换：切换发送 session/set_mode，成功后呈现确认；无效模式 ID 提示可选列表；agent 拒绝切换时呈现错误，且不影响进行中的轮次（轮次状态、挂起的权限请求、以轮次状态为依据的各项检查均保持不变）。同时可查看会话配置项（含模型当前值与可选项列表——只读展示）。

#### Scenario: 查看模式列表

- **WHEN** 执行 `:AgentMode`（无参数）
- **THEN** 呈现可用模式列表并标注当前模式

#### Scenario: 切换成功

- **WHEN** 执行 `:AgentMode plan`（plan 为有效模式）
- **THEN** 发送 session/set_mode，成功呈现确认

#### Scenario: 无效模式提示

- **WHEN** 执行 `:AgentMode bogus`
- **THEN** 提示无效并列出可选模式，不发送 RPC

#### Scenario: 切换被 agent 拒绝

- **WHEN** 执行 `:AgentMode <id>` 而 agent 返回错误
- **THEN** 呈现「模式切换被拒」及原因；不改变当前模式

#### Scenario: 轮次进行中切换被拒不影响轮次

- **WHEN** 轮次进行中（含挂起的权限请求）执行 `:AgentMode <id>`，agent 返回错误
- **THEN** 轮次仍为进行中，挂起的权限请求仍可答复；此后依赖轮次状态的限制（如轮次进行中拒绝切换会话）照常生效；轮次可正常结束

#### Scenario: 配置查看（含模型）

- **WHEN** 执行 `:AgentConfig`
- **THEN** 呈现 configOptions：模式与模型的当前值及可选项（模型只读展示）

#### Scenario: 无模式数据降级

- **WHEN** agent 未在 session/new 提供 modes 数据
- **THEN** `:AgentMode` 提示当前 agent 未提供模式列表，不发送 RPC

### Requirement: 待发上下文管理

待发上下文在聊天 buffer 中以待发区呈现（标题 + 编号列表，每项含来源标识与大小或类型）；列表变化时待发区重绘，列表为空时整块不显示。重绘使待发区高度变化时，位于其下方的流式块与工具块的位置随之同步——此后的流式输出追加到原流式块的块尾，工具状态更新改写原工具块的摘要行，不覆盖其他内容。用户可按序号移除单项或清空全部。会话切换/新建时待发列表清空（不串发到新会话）。

#### Scenario: 待发区渲染

- **WHEN** 待发列表含 N 项
- **THEN** 聊天 buffer 显示待发区：标题行 + N 行条目

#### Scenario: 移除单项

- **WHEN** 用户按序号移除某项
- **THEN** 该项从列表移除，待发区按剩余条目重绘

#### Scenario: 清空

- **WHEN** 用户清空待发上下文
- **THEN** 列表清空，待发区整块从聊天 buffer 移除

#### Scenario: 重绘后下方各块位置同步

- **WHEN** 聊天 buffer 中有正在输出的流式块或待审查的工具块位于待发区下方，用户增删或清空待发上下文使待发区高度变化
- **THEN** 后续流式输出追加到原流式块、工具状态更新改写原工具块的摘要行；待发区的条目行与其他已有内容不被覆盖

#### Scenario: 会话切换清空

- **WHEN** 待发列表非空时切换或新建会话
- **THEN** 列表清空，不随新会话的 prompt 发送
