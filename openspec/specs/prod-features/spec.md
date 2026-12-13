# prod-features Specification

## Purpose
TBD - created by archiving change add-production-features. Update Purpose after archive.

## Requirements

### Requirement: 输入区补全

输入区 insert 模式下：键入 `@` 触发文件路径补全（基于 cwd 的递归文件匹配，呈现相对路径菜单，选择后插入路径）；行首键入 `/` 触发斜杠命令补全（数据源为 agent 推送的可用命令表，无命令数据时无菜单不报错）。补全菜单项按类型分组呈现，选择不破坏输入区其余内容。

#### Scenario: @文件补全

- **WHEN** 输入区 insert 模式键入 `@` 后继续输入路径片段
- **THEN** 弹出匹配 cwd 下文件的补全菜单，选择后插入该文件相对路径

#### Scenario: 斜杠命令补全

- **WHEN** 输入区行首键入 `/` 且 agent 已推送过命令表
- **THEN** 弹出命令补全菜单（名称+描述），选择后插入命令名

#### Scenario: 无命令数据降级

- **WHEN** 行首键入 `/` 但无命令表缓存（agent 未推送）
- **THEN** 无补全菜单，正常输入，不报错

### Requirement: prompt 队列

轮次进行中发送的 prompt 进入本地 FIFO 队列（容量上限可配置，默认 5；超限提示并拒绝入队）。轮次结束（stopReason 到达、错误、权限拒绝）后自动发送队首 prompt，直至队列清空。队列非空时聊天中呈现待发计数；用户可清空队列。

#### Scenario: busy 时入队

- **WHEN** 轮次进行中从输入区发送 prompt
- **THEN** 该 prompt 入队，聊天呈现待发计数，当前轮次不受影响

#### Scenario: 轮次结束自动依序发送

- **WHEN** 队列非空且当前轮次结束
- **THEN** 队首 prompt 自动作为下一轮次发出，计数递减

#### Scenario: 队列超限

- **WHEN** 队列已达上限再次入队
- **THEN** 拒绝入队并提示上限

#### Scenario: 清空队列

- **WHEN** 用户执行清空队列命令
- **THEN** 队列清空并提示清空数量

#### Scenario: 换会话时队列清空

- **WHEN** 队列非空时发生会话切换（load/new/Stop）
- **THEN** 队列清空并提示（排队 prompt 归属原会话，不串发到新会话）

### Requirement: 成本显示

插件累计 agent 推送的 token 用量（输入/输出分别累计，跨轮次求和），可随时查询：呈现本会话累计与最近一轮明细。累计在会话加载/新建时重置。

#### Scenario: 累计呈现

- **WHEN** agent 已推送若干轮 usage 后执行 `:AgentUsage`
- **THEN** 呈现累计输入/输出 token 与最近一轮明细

#### Scenario: 换会话重置

- **WHEN** session/load、AgentSessionNew 或 AgentStop 发生
- **THEN** 累计计数清零重新开始

#### Scenario: 无标准字段的总量降级

- **WHEN** agent 推送的 usage 无 inputTokens/outputTokens（仅有总量型字段如 used）
- **THEN** 以总量口径累计并呈现（标注总量），不虚构输入/输出拆分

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

### Requirement: 图片附件

用户可将本地图片指定为待发附件：插件读取文件校验（格式 png/jpg/webp、大小上限 2MB）后以 base64 编码挂到输入区待发队列，随下一次发送以 ACP image block 一并发出；发送后附件清空。无效路径/超限/格式错误分别提示。

#### Scenario: 挂附件并发送

- **WHEN** `:AgentImage /path/pic.png` 后从输入区发送文本
- **THEN** prompt 携带 [text, image] 双 block 发出，发送后附件清空

#### Scenario: 仅图片发送（空输入区）

- **WHEN** 挂附件后输入区为空直接发送
- **THEN** prompt 仅携带 image block 发出（空输入不再是拦截条件），发送后附件清空

#### Scenario: 超限拒绝

- **WHEN** 指定超过 2MB 的图片
- **THEN** 拒绝挂载并提示大小上限

#### Scenario: 格式不符

- **WHEN** 指定非 png/jpg/webp 文件
- **THEN** 拒绝并提示支持的格式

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

