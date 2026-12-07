# Tasks: add-context-and-cancel

## 1. 轮次取消（acp-session）

- [x] 1.1 session.vim：`cancelling` 标志位 + `cancel_timer`；`export def Cancel()`——`cancelling` 时提示防重复；非 busy 提示；**直接判 `protocol.Send()` 返回值且 try/catch 包裹**（不走 SendRaw——其失败尾部 BusyClear+ScheduleDequeue 会让取消失败触发出队，评审 B3；Send 只识别 job 置空，桥死句柄未清时 ch_sendraw 抛异常，复审提示）发 `session/cancel` notification（无 id）；挂起权限按规范 MUST 以 `outcome:'cancelled'` 答复并清 `perm_id_pending`；起超时 timer
- [x] 1.2 **标志清理收口进 `BusyClear()`**（复审 W1：四处散写会漏 HandleResponse 的 error 分支——第五处出口）：`cancelling` + `cancel_timer` 只在 `BusyClear()` 清（它是 stopReason/error/Stop/SendRaw 失败的必经点）；`FirePrompt()` 加防御性清理；stopReason 分支**先读标志定文案再调 BusyClear**（顺序反了文案永远是「轮次结束」）
- [x] 1.3 超时兜底：`g:agent_shell_cancel_timeout`（默认 8000ms）timer——到时仍 cancelling → 提示「agent 未响应取消——可重试 :AgentCancel 或 :AgentStop 强制停止」并**清 `cancelling`（允许重发）**；不自动 Stop
- [x] 1.4 steering 交叉：`cancelling==true` 时 `HandleSteerError` 不计入 `steer_probe_fails`（防假降级）
- [x] 1.5 plugin：`:AgentCancel` 命令；聊天窗 **normal 态** `<C-c>` 映射（insert 态不映射；`inputlist` 等交互 API 期间 `<C-c>` 走原生中断不受映射影响——设计 D10）

## 2. 上下文注入（prod-features）

- [x] 2.1 新模块 context.vim：`CollectFile(path)`（读文件，file:// URI，按扩展名推 mime，256KB 上限截断标注）、`CollectSelection()`（`'<`/`'>` 标记——校验非 0；字符选区 `'>` col=2147483647 用 `col('$')` 截断）、`CollectDiagnostic(scope, buf)`（`getqflist()` 过滤 `valid==1 && bufnr==buf && lnum>0` + line 模式 lnum 匹配；**buf 由命令层显式传入**）；失败返回 `{}` 并给出原因
- [x] 2.2 session.vim：`pending_ctx` 列表 + `AddContext(item)` / `RemoveContext(n)` / `ClearContext()` / `PendingContext()` 导出；`ResetSessionState()` 一并清；模式判定 `ContextMode()`（preset 声明 > `agentCapabilities.promptCapabilities.embeddedContext` > 默认 text——**注意能力声明嵌套在 agentCapabilities 内**）
- [x] 2.3 **单一组包函数 `BuildBlocks(text)`**（评审 B1：原两处复制粘贴且已分叉）：text 块 + 图片块 + 上下文块（embed→resource / text→`<attached:label>` 包裹）；`SendPromptText` 与 `SteerText` 都改用它。**`CommitAttachments()` 收口到两个真正发出的函数**（复审）：`FirePrompt`（普通发送/队列出队/steer queued 降级的共同出口——唯一 Commit 点，SteerQueued 自身不 Commit 防双清）+ `FireSteer`（native 直发）；**首探路径不在发出时 Commit**——时机改为探测结果确认后：`HandleSteerResult` 成功 → Commit；`-32601` 降级 → 快照 `steer_last_blocks` 经 SteerQueued→FirePrompt 单次 Commit；**非 -32601 错误 → 清 `steer_last_blocks` 快照、槽不动（附件保留）**（修 M5-a 遗留：原 SteerText 在能力判定前清 `pending_image`，`none` 拒绝时图静默丢失）
- [x] 2.4 「提交成功即清槽」含入队（评审 W3 + 复审）：`Enqueue` **改返回 bool**——队列满拒绝入队时 prompt 未提交，附件保留（提示补「附件已保留」）；成功入队才 Commit（blocks 快照已含附件块，出队不重复携带）；排队日志补「含附件 N 项」
- [x] 2.5 `SendInput` / `SteerInput` 空输入放行扩展（评审 W2）：判定从「仅图片」扩为「图片或上下文」
- [x] 2.6 plugin 命令（`<cmd>` 友好——依赖调用时编辑窗口上下文，设计 D8）：`:AgentAddFile [path]`（无参=当前 buffer；非文件 buffer 报错）、`:AgentAddSelection`、`:AgentAddDiagnostic [line|buffer]`（默认 line）
- [x] 2.7 render.vim：`[CTX]` 待发区（标题 + 编号列表 + 大小/类型）——重绘时按标题文本重定位（防锚漂移），空列表移除整块；`:AgentContextList` / `:AgentContextRemove N` / `:AgentContextClear` 命令；高亮组 `CTX`

## 3. mock 夹具

- [x] 3.1 `on_client_response` **加 `cancelled` outcome 分支**（评审 B2：现非 approved 一律回 refusal）→ 挂起轮以 `stopReason:'cancelled'` 收尾；`session/cancel` 处理器对挂起态轮次置 `self.pending=None` 并立即以 cancelled 响应原 prompt_id（先到者生效，后到的 perm 答复因 pending 已空被忽略）
- [x] 3.2 `MOCK_SLOW_TURN=N` 慢轮次夹具（设计 D9，复审补全）：`run_turn` 入口存 `self.slow_prompt_id` + 复位 `self.cancelled`；daemon 线程每秒推计数 chunk 共 N 秒，主线程立即回 stdin 循环可收 cancel；**stdout 加 `threading.Lock`，cancel 响应与「数完」响应共用锁——先清 id 再 respond 保证单次响应**；与权限流互斥；cancel 处理器置 flag + 按 pending/slow_prompt_id 分别响应

## 4. 测试

- [x] 4.1 cancel（MOCK_SLOW_TURN 子进程）：轮次中 `:AgentCancel` → `stopReason=cancelled` 呈现 + busy 清除 + 未数完；非 busy cancel 提示；权限挂起态 cancel → perm cancelled 答复 + 轮次 cancelled（debug 落盘断言 outcome 形状，且**无「权限被拒绝」文案**）；连按只发一次；**取消后再发一轮 stopReason=end_turn 正常呈现**（W1 标志清理回归）；超时路径（`g:agent_shell_cancel_timeout` 调小 + 不响应 cancel 的 mock 模式）→ 提示且可重发；**轮次以 error 收尾后 cancelling 清除**（复审第五处出口回归）
- [x] 4.2 注入：`AgentAddFile`（内容入 pending_ctx，uri/mime 正确；超限截断标注）；`AgentAddSelection`（选区文本与行范围标签；无选区记录提示）；`AgentAddDiagnostic`（预置 quickfix → 格式化；无诊断提示；`valid=0` 条目过滤）；**上下文-only 空输入 `<CR>` 可发送**（W2）；非文件 buffer 提示
- [x] 4.3 携带形状（debug 落盘断言 wire）：embed 模式 resource 块 / text 模式 `<attached:>` 包裹；**入队场景**附件块在快照里且出队不重复携带（W3）；**队列满被拒 → 附件保留在待发区**（复审）；steer `none` 拒绝时附件保留（B1 回归）；**首探非 -32601 错误 → 附件保留**（复审 FAIL 项回归）；首探成功 / -32601 降级 → 单次 Commit
- [x] 4.4 模式判定：claude 样本握手（`agentCapabilities.promptCapabilities.embeddedContext:true`）→ embed；pi 样本（不声明）→ text；preset 显式声明覆盖
- [x] 4.5 待发区：`[CTX]` 渲染行数=项数+1；Remove 后重绘；Clear 后整块移除；新日志后重绘不漂移；会话切换清空
- [x] 4.6 回归：`./t/run.sh` 两连跑全绿（123+新增），断言对账

## 5. 文档、verify 与归档

- [x] 5.1 README：命令表补 **7** 命令（AgentCancel / AgentAddFile / AgentAddSelection / AgentAddDiagnostic / AgentContextList / AgentContextRemove / AgentContextClear）；「上下文注入」章节（三入口用法、embed/text 模式说明、pi 用户注意、推荐映射）；「取消轮次」小节（`<C-c>`、超时提示语义）
- [x] 5.2 openspec validate + verify（三维）→ 处理发现 → archive（steering spec 加「取消交叉」引用，评审 N2）
- [x] 5.3 提交 → push → CI 绿
