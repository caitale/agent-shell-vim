# Tasks: fix-user-echo

## 1. 前置：SendRaw 返回发送结果（评审 B1）

- [x] 1.1 `session.vim`：`SendRaw(msg)` 改为 `def SendRaw(msg: dict<any>): bool`——发送成功返回 true；失败时保持既有行为（`[ERR]` 日志 + `BusyClear()`）并返回 false。既有忽略返回值的调用点不动（vim9 允许丢弃返回值）。**不要**把 `Cancel()` 改回走 `SendRaw`——它刻意绕开（其失败尾部的 BusyClear 有队列副作用）

## 2. 回显函数与状态

- [x] 2.1 `render.vim`：`export def EchoUser(kind: string, text: string)`——`text ==# ''` 直接 return；`EndStream()` + 清 `did_mark_thought`；`trim(text, "\r\n", 2)` 去末尾换行（不去首尾空格）；`split(body, "\n", true)` 按行（保留空行）；逐行 `substitute(line, "\r", "", "g")` 剥 `\r`；每行带 `[kind]` 前缀经 `LogLines` 写入。先算进变量再拼接（`'[' .. kind .. '] ' .. line`），不嵌进 `$''` 插值
- [x] 2.2 `session.vim`：`var echoed_this_turn = false`；`export def IsTurnEchoed(): bool` 返回 `busy && echoed_this_turn`（render 查询用——判定量由 session 持有）；`export def TurnEchoPending(): bool` 只返回 `echoed_this_turn`（测试观察 Stop 路径清位用，理由见 design D4）
- [x] 2.2b `export def PendingPerm(): number`（实现期补）：只读返回挂起的权限请求 id。测试等「权限请求已到达」需要它——发完立刻 `AgentPermReject` 会在 id 仍为 0 时执行，`PermAnswer` 只提示「没有挂起的权限请求」就返回，权限请求永远没被答复、轮次一直挂着（实测踩坑）。此前各测试靠匹配 `[PERM]` 文本行凑合，上一轮的残留行会误命中
- [x] 2.3 清除点两处：`BusyClear()` 末尾、`ResetSessionState()` 开头各置 `echoed_this_turn = false`。在 `Stop()` 的 busy 分支加注释钉住顺序依赖：它靠**之前**的 `ResetSessionState()` 清位，两者先后不能调换（design D3）

## 3. 置位点（共三处，不是「唯一一处」——评审 B1 澄清）

- [x] 3.1 `FirePrompt(blocks, echo_text = '', echo_kind = '你')`：新增两个可选参数（用户原文、回显样式）。**先判 `SendRaw` 返回值**——失败则 return（已在 SendRaw 内 BusyClear），不回显、不置位、不 Commit（附件槽保留，符合「未成功提交不清空」）；成功则 `render.EchoUser(echo_kind, echo_text)`，再 `echoed_this_turn = echo_text !=# ''`，**然后**才 `CommitAttachments()`（顺序约束：回显必须在 Commit 之前，design D2/W7）
- [x] 3.2 `SendPromptText`：`FirePrompt(blocks, text)`；入队路径不回显——`Enqueue` 的条目新增 `text` 字段保存用户原文
- [x] 3.3 `DequeueFire`：出队时 `FirePrompt(item['blocks'], item->get('text', ''))`（出队才回显——与实际发送顺序一致）
- [x] 3.4 `FireSteer(blocks, text)`：新增原文参数；发送成功后 `render.EchoUser('你·STEER', text)` 并置位。删除 `EchoSteerText`（其「从 blocks 取首个 text block」的逻辑会被 text 模式的 `<attached:>` 正文污染）
- [x] 3.5 **`steer_last_text` 的四个读写点**（评审 B3——此前降级路径上原文无来源）：
  - 新增 `var steer_last_text = ''`
  - `SteerText`（unknown 首探发出时）：写 `steer_last_text = text`
  - `HandleSteerResult`（`was_probe` 为真时）：读它回显（样式 `'你·STEER'`）并置位，然后清空
  - `HandleSteerError` 的 -32601 降级：取用它传给 `SteerQueued(blocks, steer_last_text)`，然后清空
  - `HandleSteerError` 的其他错误：清空（消息没发出，不回显）
- [x] 3.6 `SteerQueued(blocks, text)`：新增原文参数，调 `FirePrompt(blocks, text, '你·STEER')`。两个调用点都要传：`SteerText` 的 queued 态（手里有 `text`）、-32601 降级（从 `steer_last_text` 取）
- [x] 3.7 **降级路径只回显一次**（复审发现的双显风险）：`SteerQueued` 自身**不**回显，只把原文和样式交给 `FirePrompt`，由 `FirePrompt` 统一回显。`FirePrompt` 不知道自己源自转向，所以样式由调用方传（`echo_kind`），不靠它自己判断。样式按**来源**定（用户按的是转向键 → `[你·STEER]`），不按**通道**定（虽然走的是普通 prompt）。既有的 `steer_queued_ctx` 标记用途是错误呈现，不拿它兼作回显样式

## 4. 去重

- [x] 4.1 `render.vim` `Update()` 的 `user_message_chunk` 分支：`session.IsTurnEchoed()` 为真 → 直接 return（静默跳过，不 EndStream 不写入）；否则调 `render.EchoUser('你', text)`（与本地回显同一写入器；原分支的 `EndStream()` + 清 `did_mark_thought` 已被 EchoUser 包含，删除重复）。**此分支不置位**——置位只在三个置位点发生（design D6b）

## 5. 夹具（design D7——开关只管有真实证据的两处）

- [x] 5.1 `mock_agent.py`：`MOCK_NO_USER_ECHO=1` 时**两处**不推——`run_turn` 的文本回显、`drain_server_queue` 的排队轮回显。未设置时行为不变（去重逻辑的测试对象）
- [x] 5.2 **`run_turn` 里图片占位那条推送（`[image: …]`）不受开关控制**：现有真实样本的 prompt 全是纯 text，真实桥对图片 block 推不推没有证据——不假装模拟真实
- [x] 5.3 不把 mock 默认改成「永不推」——否则去重没有夹具可测

## 6. 既有断言的反转（两条，design D8）

- [x] 6.1 `t/test_steer_modes.vim` 的 `steer_queued_no_local_echo`（`s:chat !~# '\[你·STEER\] steer-queued-msg'`）：改名并反转为**恰有一条** `[你·STEER] steer-queued-msg`——`len(filter(..., 'v:val =~# ...')) == 1`，不是 `=~#`（「至少一条」测不出双显）。原处注明：原依据「pi 会回推 user_message_chunk」被 `t/replay/pi-queued.jsonl` 的真实流量证伪（该样本 0 行 user_message_chunk）。这个场景走的是**首探 -32601 降级**路径，所以它同时是 3.5/3.7 的直接验证——原文经 `steer_last_text` 传到位、且 `FirePrompt` 只回显一次
- [x] 6.2 `t/test_protocol_session.vim` 的 `sendinput_multiline_ordered`：原断言「`[你] line one` 与 `line three` 同一行」保护的是「多行挤成一行、换行以字面 `\n` 留在行内」。**确定产出是三条**（实测，design D6b）：`[你] line one` / `[你] `（中间空行保留为前缀后为空的一行）/ `[你] line three`。反转为断言这三行依次相邻、`line one` 与 `line three` 不在同一行。原处注明行为变更原因

## 7. 新测试

- [x] 7.1 新文件 `t/test_user_echo.vim`（`MOCK_NO_USER_ECHO=1`，真实桥形态）。**所有「恰 N 条」断言一律用 `len(filter(lines, ...)) == N`**，不用 `=~#`——后者只测「至少一条」，测不出双显：
  - `echo_immediate`：发送后、轮次结束前聊天窗已有 `[你] <原文>`
  - `echo_exactly_one_per_turn`：两轮连续发送 → `[你] <原文>` 各恰一条，顺序正确
  - `echo_multiline_each_prefixed`：两行消息 → 恰两条 `[你]` 行；`echo_multiline_no_trailing_empty`：末尾带换行仍恰两条（不多出空续行）；`echo_multiline_blank_line_kept`：`a/空/c` → 恰三条，中间是 `[你] `（空行保留）
  - `echo_attachment_only_no_empty_line`：仅附件无文字 → 不出现 `^\[你\] *$`（内容为空的回显行）
  - `echo_send_fail_no_echo`：agent 已停时发送 → 不出现 `[你]`，有 `[ERR]`；且待发区附件**仍在**（发送失败不清槽）
  - `echo_queue_not_until_dequeue`：busy 时第二条入队 → 入队后不出现其 `[你]`；前一轮结束后恰出现一条
- [x] 7.2 新文件 `t/test_user_echo_dedupe.vim`（默认形态，mock 会推）：
  - `dedupe_no_double`：一轮发送 → `[你] <原文>` 恰一条（本地回显 + 推回被吞）
  - `dedupe_second_turn_not_swallowed`：两轮 → 恰两条（BusyClear 清位，第二轮不被第一轮吞）
  - `stop_clears_echo_flag`：轮次中（`TurnEchoPending()` 为 true）Stop → `IsBusy()` 为 false **且** `TurnEchoPending()` 为 false。**必须用 `TurnEchoPending()` 而不是 `IsTurnEchoed()`**：后者返回 `busy && …`，Stop 后 `busy` 本就是 false，用它断言恒为真，测不到位有没有被清（复审 W2）。也**不能**靠后续行为测——重新握手时 `session/new` 响应会再调一次 `ResetSessionState()` 兜底清位，把 Stop 那一次是否生效掩盖掉
  - `dedupe_replay_when_idle`：无轮次时 Dispatch 一条 `user_message_chunk` → 显示（历史回放）
- [x] 7.2b **钉住已知边界：服务端排队的消息会双显**（design Risks 首条）。在 `MOCK_STEER=queued` 形态下（`t/test_steer_modes.vim` 已有 busy 中发 queued 转向的场景）加一条断言：busy 时发的排队消息，最终聊天里出现**两条**——一条 `[你·STEER] <msg>`（本地回显）、一条 `[你] <msg>`（前一轮结束后 mock 推回）。**断言名要让人一眼看出这是已知行为**（如 `known_server_queued_msg_shows_twice`），注释写明：触发需要桥同时「推 user_message_chunk」和「服务端排队」，真实两桥都不推（`pi-queued.jsonl` 0 行），只有 mock 会触发。这条断言的价值是**让边界可见**——以后若数字变了（变 1 说明有人改了清位逻辑，可能吞历史回放；变 3 说明有新 bug）测试会红
- [x] 7.3 steering 回归（计数断言）：native 路径 `[你·STEER] <原文>` 恰一条；**带上下文附件的转向**只回显用户文字，不出现 `<attached:` 字样；首探其他错误不回显（`[你·STEER]` 零条）。首探 -32601 降级的回显由 6.1 覆盖（恰一条，不双显——3.7 的直接验证）
- [x] 7.4 `ContextChanged` 顺序：带附件发送后，`[你]` 行紧随其后且 `[CTX]` 待发区已清（相邻断言，钉住「回显在 Commit 之前」）

## 8. 文档、verify 与归档

- [x] 8.1 README：Roadmap「已知缺陷」移除该项；相关章节补一句「自己发的消息本地回显」
- [x] 8.2 openspec validate + verify（三维；**重点核对 tasks 7.x 声明的每条断言名都存在于结果文件**——上一个 change 的 verify 曾发现 6 项声明无断言）→ archive → 合并 spec delta（chat-ui ADDED、steering MODIFIED、acp-session MODIFIED）
- [x] 8.3 真实 agent 确认：`t/smoke_real_ctx.vim` 加一条「每轮都有 `[你]` 行」的断言，在 claude / pi 上各跑一次
- [ ] 8.4 提交 → push → CI 绿（按 headSha 核对 run，不看「最近一条」）
