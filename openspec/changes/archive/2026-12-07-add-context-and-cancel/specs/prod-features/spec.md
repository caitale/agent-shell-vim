## ADDED Requirements

### Requirement: 上下文注入

用户可将代码上下文作为待发附件加入会话，随下一次发送的 prompt 一并携带（不单独触发轮次）：当前 buffer 或指定文件（全文快照）、visual 模式选区、当前 buffer 的诊断（按 quickfix 通用路径采集，可选光标行或整个 buffer）。每项附件记录来源标识（文件名或文件名:行范围）、MIME 类型与内容文本；无效来源（非文件 buffer / 不存在的路径 / 无诊断）提示原因且不加入。

#### Scenario: 注入文件

- **WHEN** 在文件 buffer 中执行注入文件（无参数）
- **THEN** 该 buffer 的当前内容作为待发上下文加入列表，来源标识为文件名，随下一次发送携带

#### Scenario: 注入选区

- **WHEN** 在 visual 模式选中文本后执行注入选区
- **THEN** 选中行范围的文本作为待发上下文加入，来源标识含文件名与行范围

#### Scenario: 无选区记录

- **WHEN** 在没有选区记录的 buffer（如从未选区过的聊天 buffer）中执行注入选区
- **THEN** 提示没有选区记录，不加入任何附件

#### Scenario: 注入诊断

- **WHEN** 执行注入诊断且当前 buffer 在 quickfix 中有有效诊断条目
- **THEN** 该 buffer（或指定行）的诊断以「路径:行号: 类型: 内容」格式作为待发上下文加入（无效条目与无行号条目不计）

#### Scenario: 无诊断

- **WHEN** 执行注入诊断但当前 buffer 没有有效诊断条目
- **THEN** 提示当前无诊断，不加入任何附件

#### Scenario: 文本大小上限

- **WHEN** 注入的文本超过大小上限
- **THEN** 内容截断至上限并标注已截断（含原始大小），仍作为附件加入

#### Scenario: 非文件 buffer

- **WHEN** 在非文件类型 buffer（如聊天 buffer）中无参执行注入文件
- **THEN** 提示当前 buffer 不是文件，不加入任何附件

### Requirement: 上下文携带模式

待发上下文随 prompt 携带的块形态由模式决定：embed 模式以资源块（type=resource，含 uri/mimeType/text）携带；text 模式将内容以带来源标签的文本块拼入 prompt。模式判定优先级为 preset 显式声明 > 握手响应声明的 embeddedContext 能力 > 默认 text。两种模式下附件均随下一次发送清空。

#### Scenario: 能力声明则 embed

- **WHEN** agent 握手响应声明 embeddedContext 能力且未显式配置模式
- **THEN** 附件以资源块形态随 prompt 发送

#### Scenario: 未声明则 text

- **WHEN** agent 握手响应未声明 embeddedContext 能力且未显式配置模式
- **THEN** 附件内容以带来源标签的文本块拼入 prompt

#### Scenario: 显式声明覆盖

- **WHEN** preset 显式声明携带模式
- **THEN** 以声明为准，握手能力声明不参与判定

#### Scenario: 发送后清空

- **WHEN** 携带附件的 prompt 被提交（直接发出或因轮次进行中成功入队）
- **THEN** 待发列表清空，聊天呈现已发送/排队附件的摘要；入队的附件随该条 prompt 的快照携带，出队发送时不重复

#### Scenario: 仅附件无文本

- **WHEN** 待发列表非空而输入区为空，用户按发送
- **THEN** 仅携带附件的 prompt 被提交（附件-only 是合法 prompt）

#### Scenario: 未成功提交不清空

- **WHEN** 携带附件的请求未被成功提交——因发送前校验被拒（agent 不支持转向而拒绝 steering）、入队被拒（队列已满）、或转向能力探测失败
- **THEN** 待发附件保持不变，未被静默丢弃，提示中说明附件已保留

### Requirement: 待发上下文管理

待发上下文在聊天 buffer 中以待发区呈现（标题 + 编号列表，每项含来源标识与大小或类型）；列表变化时待发区重绘，列表为空时整块不显示。用户可按序号移除单项或清空全部。会话切换/新建时待发列表清空（不串发到新会话）。

#### Scenario: 待发区渲染

- **WHEN** 待发列表含 N 项
- **THEN** 聊天 buffer 显示待发区：标题行 + N 行条目

#### Scenario: 移除单项

- **WHEN** 用户按序号移除某项
- **THEN** 该项从列表移除，待发区按剩余条目重绘

#### Scenario: 清空

- **WHEN** 用户清空待发上下文
- **THEN** 列表清空，待发区整块从聊天 buffer 移除

#### Scenario: 会话切换清空

- **WHEN** 待发列表非空时切换或新建会话
- **THEN** 列表清空，不随新会话的 prompt 发送
