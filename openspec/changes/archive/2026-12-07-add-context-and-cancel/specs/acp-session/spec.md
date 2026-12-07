## ADDED Requirements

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
