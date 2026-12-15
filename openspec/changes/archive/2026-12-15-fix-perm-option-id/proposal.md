# Proposal: fix-perm-option-id

## Why

**已发布的 bug（v0.1.0 起所有版本）**：权限请求到达后按 `y`，插件回发的是写死的 `allow_once`；按 `n` 回发 `reject_once`。但真实 agent 的 optionId 是它自己定的：

| agent | 真实的 optionId | 插件回发的 | 对得上吗 |
|---|---|---|---|
| claude-agent-acp | `allow-once`（连字符）/ `allow-with-updates` / `reject` | `allow_once` / `reject_once` | **否** |
| pi-acp | `yes` / `no` | `allow_once` / `reject_once` | **否** |

agent 收到一个它没提供的 optionId——轻则报错，重则那一轮卡住。

**为什么测试一直是绿的**：mock 夹具发的 `{optionId: "allow_once", kind: "allow_once"}`——optionId 恰好等于 kind，和写死的值一模一样。夹具和 bug 互相掩护。既有测试里也**没有一条**断言「回发的 optionId 是请求里真实存在的」。

**spec 其实早就要求了**：「允许」场景写的是「**对应 optionId** 的选择被回发」——实现从来没满足过。

**触发条件窄**（2026-12-14 源码 + 真机实证）：claude 默认 mode 是 `auto`，文件修改自动放行，只有切到 `default`（Manual，"Always ask before making changes"）才发权限请求；pi 的内置工具不问，只有扩展 UI 才发。所以在默认配置下碰不到——但一旦碰到就是硬错误，而且 `:AgentMode` 切 Manual 是现成的操作。

**第二个 bug（修第一个时在真机上撞到的，更靠前）**：插件用 `perm_id_pending == 0` 表示「没有挂起的权限请求」。但 claude-agent-acp 的权限请求 **id 从 0 开始**（真机三次运行全是 `"id": 0`）——真实 claude 的**第一个**权限请求永远被当成「没有挂起」，`y` 得到「当前没有挂起的权限请求」，那一轮卡死。**不修它，optionId 的修复根本到不了 agent。** JSON-RPC 2.0 规范允许 id 为 0、负数、字符串——数值哨兵不可靠，改用独立的布尔。

**选项名也从来没显示对过**：`HandlePermission` 取 `text` 字段，两个真实桥发的都是 `name`——真实 agent 的选项名一直是回退到 optionId 显示的。

## What Changes

- **答复按选项的 `kind` 找**：`y` 回发请求里**第一个 `kind` 以 `allow` 开头**的选项的 optionId；`n` 回发第一个 `reject` 类的。语义在 `kind`（ACP 枚举 `allow_once` / `allow_always` / `reject_once` / `reject_always`），optionId 是 agent 自定的不透明 id
- **找不到对应类别时提示且不发**：不回退到任何硬编码值——那还是「发一个不存在的 optionId」
- **选项名用回退链 `text → name → optionId`**（逐个判空——键存在但为空串时 `get` 不回退）：两个真实桥发 `name`，mock 发 `text`
- **挂起权限的状态收口成一个清理函数**：`perm_id_pending` 与新增的 `perm_options` / `perm_kinds` 在同一处清
- **mock 夹具改成真实形状**：optionId **故意不等于** kind——`{optionId: "allow-once", name: "Yes", kind: "allow_once"}`（claude-agent-acp 的形状）。这样再有人写死 optionId，测试立刻红

## Non-Goals

- **不做数字键 / 醒目的权限块 / 多选项编号**：那是视觉分层 change 的事，且真实 agent 在默认配置下几乎不发权限请求
- **不实现「总是允许」的独立入口**：`y` 取的是第一个 allow 类选项——claude 发 `allow-once` 在前、`allow-with-updates` 在后，所以 `y` 仍是一次性允许。要「总是允许」得另加入口，不在本次
- **不改 `:AgentPermAllow` / `:AgentPermReject` 的命令名**：50 处测试与 README 的 vimrc 配置都在用
- **不改权限行的文本**：`Agent 请求权限 → y 允许 / n 拒绝  [...]` 是 27 处代码的锚

## Capabilities

**Modified**：
- `acp-session`——「权限请求审批」：正文写明「允许 / 拒绝按选项的 kind 判定，回发的是请求里真实存在的 optionId」；新增两个场景：选项 id 非标准时正确答复、请求里没有对应类别时提示不发

## Impact

- **代码**：`session.vim`（`HandlePermission` / `PermAnswer` / 新增 `FirstOptionKind` 与 `ClearPendingPerm`）、`render.vim` 的 `y` / `n` 映射、`plugin` 的两个命令
- **兼容**：命令名、键位、权限行文本都不变；mock 的 optionId 变了但 50 处 `AgentPermAllow/Reject` 调用不受影响
- **发版**：仅修复 → patch（v0.6.1）。发布说明要**如实写触发条件**
