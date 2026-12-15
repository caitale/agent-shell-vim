## MODIFIED Requirements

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

