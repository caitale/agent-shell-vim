# Tasks: fix-perm-option-id

## 1. mock 夹具先改（让它不再掩护 bug）

- [x] 1.1 `t/mock_agent.py`：权限请求的 `options` 改成 claude-agent-acp 的真实形状——`[{optionId:"allow-once", name:"Yes", kind:"allow_once"}, {optionId:"reject", name:"No", kind:"reject_once"}]`。**optionId 故意不等于 kind；只发 `name` 不发 `text`**
- [x] 1.2 mock 记住自己发出去的选项（`self.perm_options`），`on_client_response` 改成按它判断：optionId 在列表里且 `kind` 以 `allow` 开头 → 批准；在列表里且 `reject` 类 → 拒绝；**不在列表里 → 像 agent 一样回 error 响应并打 stderr 诊断**（不再静默当「拒绝」）
- [x] 1.3 **先跑一遍全量确认 mock 改完后的基线**：修插件之前，用新 mock 跑——预期 `AgentPermAllow` 之后的那一轮全部超时变红（插件回发的 `allow_once` 新 mock 不认识）。**这一遍红是夹具在起作用的证据**，记下红了哪些断言

## 2. 插件

- [x] 2.1 `session.vim`：新增 `perm_pending`（bool，**唯一的「有没有挂起」判据**）、`perm_options` / `perm_kinds`；`perm_id_pending` 类型放宽为 `any`、无挂起时 `v:null`。新增 `ClearPendingPerm()` 一次清四个字段；**`perm_id_pending = 0` 的 4 处**（Stop / Cancel / PermAnswer / 轮次结束）全部改为调它。**6 处 `perm_id_pending == 0 / != 0` 的判断全部改用 `perm_pending`**
- [x] 2.2 `HandlePermission`：存下每个选项的 optionId 与 kind（两次 `mapnew` 同一个 `opts`，下标对齐）；选项名用回退链 `text → name → optionId`，**逐个判空**。**行文本不变**（`Agent 请求权限 → y 允许 / n 拒绝  [...]` 是 27 处代码的锚）
- [x] 2.2b `PendingPerm()`：有挂起返回 id、无挂起返回 **`-1`**（原来返回 0——对 `id = 0` 的挂起与「无」无法区分）。既有 18 处 `PendingPerm() > 0` 的测试锚用的是 mock（id 900+），不受影响
- [x] 2.3 新增 `export def FirstOptionKind(prefix: string): string`：返回第一个 kind 以 `prefix` 开头的选项的 optionId；没有 → `''`。用 `stridx(...) == 0` 做前缀匹配
- [x] 2.4 新增 `PermAllow()` / `PermReject()`：`!perm_pending` → 沿用既有提示；`FirstOptionKind` 返回空 → 提示「请求里没有允许类 / 拒绝类选项，未发送」且 return；否则 `PermAnswer(oid)`。`PermAnswer` 的守卫也改用 `perm_pending`
- [x] 2.5 `plugin/agent-shell.vim`：`AgentPermAllow` / `AgentPermReject` 改为调 `PermAllow()` / `PermReject()`——**命令名不变**
- [x] 2.6 `render.vim` `SetupWindow`：`y` / `n` 的映射改为调 `PermAllow()` / `PermReject()`——**键位不变**

## 3. 测试

- [x] 3.1 新文件 `t/test_perm_option.vim`（mock）：
  - `perm_allow_real_id`：权限到达 → `AgentPermAllow` → 这一轮正常跑完（mock 认得 `allow-once`）且聊天含「已答复：allow-once」——**不是 `allow_once`**
  - `perm_reject_real_id`：`AgentPermReject` → 轮次以 refusal 结束，聊天含「已答复：reject」
  - `perm_y_key_real_id`：在聊天窗里按 `y`（`win_execute` + `normal y`）→ 同 `perm_allow_real_id`
  - `perm_label_from_name`：权限行含 `Yes` 与 `No`（新 mock 只发 `name`）
  - `perm_nonstandard_injected`：用 `Dispatch` 注入 pi 形态 `[{optionId:"yes", kind:"allow_once"}, {optionId:"no", kind:"reject_once"}]` → `AgentPermAllow` 回发 **`yes`**（用 `g:agent_shell_debug` 落盘后断言流量里的 optionId）
  - `perm_three_options`：注入 claude 的 3 选项形态（`allow-once` / `allow-with-updates` / `reject`）→ `AgentPermAllow` 回发 `allow-once`（第一个 allow 类，一次性允许）
  - `perm_no_reject_kind`：注入全是 allow 类（pi 的 `choice-0` / `choice-1`）→ `AgentPermReject` 提示且**不发**（`PendingPerm()` 仍 > 0；流量里没有这条 id 的响应）
  - `perm_label_text_fallback`：注入带 `text` 的形态 → 显示 `text`；`text` 为空串、`name` 非空 → 显示 `name`（**钉住「键存在但为空要回退」**）
  - `perm_id_zero_is_pending`：用 `Dispatch` 注入 **`id: 0`** 的权限请求（claude-agent-acp 的真实形态）→ `PendingPerm()` 返回 **0**（不是 -1）；`AgentPermAllow` 回发的响应 **id 为 0**、optionId 正确。**不直接用 `PendingPerm() > 0` 当锚**（对 0 为假）
  - `perm_id_zero_y_key`：`id: 0` 的挂起下在聊天窗按 `y` → 响应回发（守卫不再拦）
  - `perm_state_cleared_on_stop`：权限挂起时 `AgentStop` → `perm_options` 清空（经 `HasPendingOptions()` 之类的 export，或用 `AgentPermAllow` 提示「没有挂起」间接断）
- [x] 3.2 挂进 `t/run.sh`
- [x] 3.3 突变验证（副本的 `t/` 目录）：
  - ① `PermAllow` 改回 `PermAnswer('allow_once')` → `perm_allow_real_id` / `perm_y_key_real_id` 红
  - ② `FirstOptionKind` 改成按 optionId 前缀找 → `perm_nonstandard_injected` 红（pi 的 `yes` 不以 `allow` 开头）
  - ③ 去掉「找不到 → return」改回硬编码 → `perm_no_reject_kind` 红
  - ④ 回退链改成嵌套 `get('text', get('name', …))` 不判空 → `perm_label_text_fallback` 红
  - ⑤ mock 改回旧形状（optionId == kind）→ **突变 ① 不再红**——这就是「夹具掩护 bug」的证明，记进 verify 报告
  - ⑥ 守卫改回 `perm_id_pending == 0` → `perm_id_zero_is_pending` / `perm_id_zero_y_key` 红
  - ⑦ mock 的权限 id 改成从 **0** 起（`perm_id = self.uid - 1` 之类）跑全量 → 若 18 处 `PendingPerm() > 0` 的锚里有红的，说明那些测试也绑定了「id 为正」的夹具假设——如实记录

## 4. 回归与对账

- [x] 4.1 全量 `./t/run.sh` 两连跑 + 按名对账。1.3 那一遍红掉的断言现在应全绿；**50 处 `AgentPermAllow/Reject` 的既有测试预期不受影响**
- [x] 4.2 真机冒烟（**已在 2026-12-15 触发**：claude `:AgentMode default` 切到 Manual → 改文件 → 权限请求到达，3 个选项、`name` 字段、`id: 0`）：修完后重跑——`AgentPermAllow` 后文件被改、流量里对 `id: 0` 的响应 optionId 是 `allow-once`

## 5. 评审、verify 与发版

- [x] 5.1 subagent 评审四工件（对照真实代码 + 两个桥的源码）
- [x] 5.2 verify 三维 → archive → 合并 spec delta
- [ ] 5.3 提交 → push → CI 绿 → 发 **v0.6.1（patch）**。发布说明**如实写触发条件**（claude Manual 模式 / pi 扩展 UI；默认 `auto` 模式不触发）与「自 v0.1.0 起存在」（`git show v0.1.0:…` 核对，输出先落变量再数）
