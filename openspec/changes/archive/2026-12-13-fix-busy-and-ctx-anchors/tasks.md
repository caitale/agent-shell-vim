# Tasks: fix-busy-and-ctx-anchors

## 1. A：独立于轮次的请求失败不碰轮次状态

- [x] 1.1 `session.vim` `HandleResponse` 的错误分支：`id_list`、`id_load`、`id_set_mode` 三处各加 `return`（与 `id_steer` 同构）。`id_load` 的 `return` 加在既有的 `EndReplaySuppression()` 与失效条目处理**之后**。`else` 分支保留 `BusyClear()`（prompt 的失败落在这里）
- [x] 1.2 测试：在 `t/test_session_switch.vim` 新增 case `mode_reject_busy`（它已有 `WaitPerm` / `WaitTurns` 辅助，且 `switch` 那组本来就在测 busy 守卫）：
  - `mode_reject_keeps_busy`：轮次挂起（`PendingPerm() > 0`）时 `AgentMode reject_me` → `IsBusy()` 仍为 true
  - `mode_reject_keeps_perm`：`PendingPerm()` 仍 > 0（权限请求没被顺手清掉）
  - `mode_reject_error_shown`：聊天里「模式切换被拒」恰一条
  - `mode_reject_guard_restored`：先 `AgentSessionList`，再 `:AgentSessionLoad 1` → 被守卫拦住（出现「轮次进行中」**且** `SessionId()` 不变）——A 的后果的直接验证。**用有参形式**（评审 W3）：无参会取握手会话的 sid，mock 对它回 error，突变时那一半断言空真
  - `mode_reject_turn_finishes`：答复挂起的权限后轮次正常结束
- [x] 1.3 测试：同文件新增 case `load_error_busy`——load 的 error 在轮次期间到达（评审 W1，A 的同类漏网，最现实的一条）：
  - `load_error_keeps_busy`：轮次挂起时直调底层 `session#LoadEntry({'sessionId': 'sess_mock_expired', …})` → mock 立刻回 -32602 → `IsBusy()` 仍为 true
  - `load_error_keeps_perm`：`PendingPerm()` 仍 > 0
  - `load_error_shown`：「session/load 失败」恰一条（错误本身照常呈现）
  - `load_error_guard_restored`：`:AgentSessionLoad 1` 被守卫拦住
  - **测试注释写明**：直调底层 `LoadEntry` 是为了模拟「load 更早发出、error 在轮次期间才到」的时序，**绕过了 busy 守卫**——命令层在轮次中发不出 load
- [x] 1.4 挂进 `t/run.sh` 的 `test_session_switch` case 列表

## 2. B：待发区高度变化后两个行号锚同步

- [x] 2.1 `render.vim` `ContextChanged` 原地替换分支：`appendbufline` 之后、`FollowTail` 之前，`var delta = len(rows) - old_h`；`stream_lnum > 0 && stream_lnum >= start + old_h` 则 `+= delta`；遍历 `tool_blocks`，`>= start + old_h` 的项 `+= delta`
- [x] 2.2 新文件 `t/test_ctx_stream_anchor.vim`（Dispatch 直喂；**`Dispatch` 的封装必须包 `try/catch`**——评审 W4：修前情形 3 会抛 E684 中止脚本、跳过后面的对照）。设计 D4 的六个情形各一组：
  - `ctx_shrink_keeps_anchor`：`[CTX]` 2 项 → 流式块开着 → `RemoveContext(1)` → 后续 chunk。`SepIntact()` 且后续 chunk 与流式块首行特征在同一行
  - `ctx_grow_keeps_anchor`：1 项 → 流式块开着 → `AddContext` → 后续 chunk。同上
  - `ctx_clear_keeps_anchor`：3 项 → 流式块开着 → `ClearContext` → 后续 chunk。同上
  - `log_below_stream_is_safe`（对照）：流式块开着 → `render.Log` 在下方插一行 → 后续 chunk。同上——证明没被改坏
  - `ctx_below_stream_is_safe`（对照）：流式块先开 → 再加 `[CTX]` → 增删 → 后续 chunk。同上
  - `tool_block_keeps_anchor`：`[CTX]` 1 项 → `tool_call` → `AddContext`（块在工具块上方变高）→ `tool_call_update`。断言三条：摘要行已更新为 completed（恰一条）、旧的 `pending` TOOL 行 0 条、`[CTX]` 的条目行**还在**（没被覆盖）
  - 每组先 `ClearContext()` + `EndStream()` + 清空历史区，保证组间独立
- [x] 2.3 挂进 `t/run.sh`

## 3. 回归与对账

- [x] 3.1 既有 `AgentMode reject_me` 断言（`t/test_protocol_session.vim`，空闲态）保持通过
- [x] 3.2 既有 `ctx_*`、`sendinput_*`、尾部跟随、`stream_*`、diff 审查相关断言保持通过（`tool_blocks` 的平移不能弄坏既有的工具块渲染）
- [x] 3.3 全量 `./t/run.sh` 两连跑 + 按断言名对账（基线 339）

## 4. 评审、verify 与归档

- [x] 4.1 评审意见的落位复核（W1 已扩范围、W2 已扩范围、W3 改有参、W4 加 try/catch）；范围扩大后是否需要复审由作者判断
- [x] 4.2 突变验证：A 去掉三个 `return` 中的任一个 → 对应 case 红；B 去掉 `stream_lnum` 平移 → 情形 1-3 红、对照不红；去掉 `tool_blocks` 平移 → 工具块 case 红
- [x] 4.3 verify 三维（tasks 声明的每条断言名都存在于结果文件）→ archive → 合并 spec delta（prod-features 两条 MODIFIED、chat-ui 一条 MODIFIED）
- [ ] 4.4 README：Backlog 移除「评审顺带发现的两个独立缺陷」
- [ ] 4.5 提交 → push → CI 绿（按 headSha 核对 run）。**不发版**
