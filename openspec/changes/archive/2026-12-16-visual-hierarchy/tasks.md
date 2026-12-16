# Tasks: visual-hierarchy

## 1. 着色（`render.vim`）

- [x] 1.1 **级别表**：新增一份 script-local 的 `dict`，列出全部 17 种级别及其归层（重要 / 普通 / 噪音）——**14 种静态调用**（`SESS` `ERR` `STEER` `DIFF` `IMG` `QUEUE` `UI` `ACP` `MODE` `USE` `PERM` `CTX` `RPLY` `CFG`）+ **3 种条件触发**（`PLAN` `CMD` `LOG`）。**不含 `TOOL`**——它只出现在现有 syntax 里、零调用，是幽灵（三审）；真实文本是 `▸ TOOL …`，由 1.2 单独一条 match 处理。**级别表跨模块**：`DIFF` 全在 `diff.vim`、`RPLY` 全在 `replay.vim`、`SESS` 一半在 `sessions.vim`、`USE` / `PLAN` / `CMD` 各有一处是 `render.vim` 内部不带 `render.` 前缀的 `Log()`——实现时别只扫 `session.vim`。级别表是 syntax 命令的**唯一来源**——D1 的 end 清单由它 + 一份固定的「非标签行」清单（`[你]` `[你·STEER]` `[STEER]` `▸ TOOL` `«/as»` 两条分隔线）拼出来，两处紧挨着定义
- [x] 1.2 `SetupHighlight()` 重写，**开头先 `ClearOwnSyntax(wid)`**（design D2：从 `syntax list` 取全部 `AgentShell*` 项名逐个按名清——**`syntax clear AgentShell*` 是无效写法**，Vim 把它当高亮组名找、报 E28、一项都不清；实现期实证）。然后**按这个固定顺序**（为可读；正确性不再依赖顺序）：①每种级别一条整行的 `syntax match`（`^\[XXX\].*`）+ `[你]` `[你·STEER]` / `[STEER]` + **`▸ TOOL` 摘要行**（现状从未匹配上）+ 两条分隔线；②`AgentShellAI` 改为 `syntax region`，**start 排除思考行**——`/^\[AI\]\%( …（思考中）\)\@!/`（design D1）；**end 模式从级别表生成**，成员见 design D1 的清单（17 级别 + `[你]` + `[你·STEER]` + `▸ TOOL` + `«/as»` + 两条分隔线；**不用泛化的「以 [ 开头」**），`contains=AgentShellCode`；③思考行 match；④代码行 match（两种形态）。所有高亮组链接到 Vim 语义组，**不硬编码色号**。**`AgentShellTOOL` 幽灵组删除**
- [x] 1.3 思考行 `…（思考中）` 与代码行用单独的高亮组。思考行靠 region 的 start 排除，**不靠定义顺序**；代码行与思考行都必须 `contained` 并在 AI region 的 `contains=` 里（思考行落在上一个 region 内部，非 contained 会被回答色盖住——实现期实测）。末尾 `syntax sync fromstart`
- [x] 1.4 `Log()` **不加 `weight` 参数**：按级别归层即可（design D2）。`SESS` / `DIFF` 各整体归「重要」，不按调用点细分；`UI` 留「普通」（实现后看真实观感再定）
- [x] 1.5 `SetupWindow()` 加 `conceallevel=2 concealcursor=n`（**`n` = normal 模式下光标行也隐藏**，insert 下不隐藏——用户在输入区打字时看得见）；`AgentShellFold` 的 syntax 加 `conceal`。`«/as»` 独占的那一行会显示为空行（`conceallevel=3` 才整行隐藏，不用 3）
- [x] 1.6 `g:agent_shell_highlight = 0` 时整体跳过——**包括 `conceallevel`**（design D4：两个选项同进同退。`conceallevel=2` 对窗口内所有带 `conceal` 的语法生效，不只对本插件的；关掉高亮 = 别动显示）

## 2. 轮次分隔（`session.vim` + `render.vim`）

- [x] 2.1 `render.vim` 新增 `export def Separator()`：**先 `EndStream()` 再** `LogLines(['──────'])`，高亮 `NonText`。不依赖「stopReason 之前一定有 `usage_update` 触发过 `EndStream`」——取消路径就不发 usage、流式块还开着（design D3）。这里调的是 `EndStream()` 而不是 `EndTurn()`：围栏状态随后由 `BusyClear()` → `EndTurn()` 清
- [x] 2.2 `session.vim` 的 `HandleResponse`：stopReason 分支里，在 `if was_cancelling || stop ==# 'cancelled'` **之前**调 `render.Separator()`——**「轮次已取消」与「轮次结束」两条文案共用**（取消也是一轮结束）。只在 stopReason 分支加（`SendRaw` 失败 / prompt error 分支不加——那不是「一轮结束」）。**三审已在副本实测**：打上分隔线后全量 478/478 绿、0 FAIL——这一项对既有断言零破坏
- [x] 2.3 确认调用顺序：`Separator()` 在 `BusyClear()` 之前——`ScheduleDequeue()` / `RunDeferredSwitch()` 都在 `BusyClear()` 里，出队的新一轮 `EchoUser` 落在分隔线之下；`input_lnum` 由 `LogLines` 自动 +1

## 3. 计划与代码块（`render.vim`）

- [x] 3.1 `Update()` 的 `plan` 分支：渲染全部 entries。首行 `[PLAN] <mark> <content>`，其余行 `      <mark> <content>`（6 个空格缩进对齐）。mark：`completed` → `✔`，`in_progress` → `▶`，其他 → `○`。**真机零样本**——形态以 ACP 规范 + mock 为准。既有断言 `plan_update_rendered`（`t/test_protocol_session.vim:102`，匹配 `\[PLAN\]`）只匹配首行，预期不受影响——实现后核对
- [x] 3.2 `in_code` 状态 + `StreamChunk` 的回填逻辑（design D6）：每遇换行，取刚结束的行——**就是此刻的 `stream_lnum` 本身，循环里不要用 `-1`**（复审纠正）；**先剥掉行首的 `[AI] ` 前缀**再判断（评审 W6：首行常是 `[AI]` + 三个反引号 + 语言名）——是围栏行就翻转 `in_code`、不加前缀；否则 `in_code` 时给该行加代码前缀（首行加在 `[AI] ` 之后）。**当前行（最后一段）还没结束**，它的回填等下一个 chunk 的换行
- [x] 3.3 **末行悬空**（三审新增）：用 `code_pend` 记「有一行等回填」；**每次 `EndStream()`** 里若 `in_code && code_pend > 0` 先补做回填（只改那一行，**不动 `in_code`**）。真实 claude 的合并整条消息**常常不以 `\n` 结尾**——不补的话代码块的最后一行会裸着
- [x] 3.4 **围栏状态跨流式块保留**（扫地僧五审 M1，design D6）：新增 `export def EndTurn()` = `EndStream()` + 复位 `in_code` / `code_pend`；**`EndStream()` 本身不再复位围栏状态**。`session.vim` 里只有两处改调 `render.EndTurn()`——`BusyClear()`（`session.vim:1033`，轮次结束）与 `ResetSessionState()`（`:1119`，会话切换）；回放抑制那处（`:775`）与 `render.vim` 内部 6 处继续调 `EndStream()`。每块复位会让「围栏开着时被 usage / tool_call 打断」后的闭合围栏被当成开围栏（探针 `t/probe_visual3d.vim` 实证）
- [x] 3.5 `AgentShellCode`：两条 syntax match——首行形态（`[AI]` + 代码前缀 + 正文）与续行形态（代码前缀在最前），链接 `CursorLine`，放进 `AI` region 的 `contains=`（三审实测：`│ print(1)` 行读到 `AgentShellCode`，其余仍是 `AgentShellAI`）。**不要用纯 syntax 的围栏 region**（design D6：`contained` region 的 end 不受外层约束，未闭合时会越过日志行——实测否决）

## 4. 测试

- [x] 4.1 新文件 `t/test_visual.vim`（**44 条**）与 `t/test_visual_turn.vim`（**22 条**，五场景各一进程：normal 7 / cancel 5 / sendfail 4 / stop 3 / error 3）（有窗口——`AgentOpen` 后在窗口上下文里取 `synID`；取法照 `t/probe_visual3.vim`：`win_execute(wid, 'call setbufvar(bufnr(), "as_syn", synID(l, c, 1))')` 再 `getbufvar` 回读）：
  - `visual_ai_continuation_colored`：`[AI]` 后 3 个裸续行 + 一个 `[ACP]` 行 → 续行首列与中间列的 `synID` 都是 `AgentShellAI`，`[ACP]` 行是 `AgentShellACP`
  - `visual_ai_region_ends_at_separator`：`[AI]` 之后直接是分隔线 → 分隔线不是 `AgentShellAI`
  - `visual_ai_region_ends_at_tool`：`[AI]` 之后是 `▸ TOOL …` 行（评审 W3：它不以 `[` 开头）→ 工具行不是 `AgentShellAI`；`«/as»` 闭合行也不是（三审补）
  - `visual_tool_line_colored`（三审新增）：`▸ TOOL …` 摘要行的 `synID` 是工具组——现状是 `NONE`，这条钉住幽灵 `TOOL` 的修复
  - `visual_every_level_colored`：对级别表里 17 种级别各写一行 → 每行首列 `synID` 非空且不等于 `Normal`
  - `visual_level_then_ai_no_leak`：对 17 种级别 + 非标签行清单各写「该行 + `[AI]` 行 + 续行」→ 续行是 `AgentShellAI`、级别行是它自己的组
  - `visual_think_line_excluded_from_region`（扫地僧 Major 2，**合成顺序**——钉 start 排除）：`[AI] …（思考中）` + 一个裸续行 + `[AI] answer` + 续行 → 思考行是思考组；**思考行后的裸续行不是 `AgentShellAI`**；`[AI] answer` 及其续行是 `AgentShellAI`
  - `visual_think_mid_answer`（五审 m3，**真实到达顺序**）：用 `render.Update` 回放——先来一个 `agent_message_chunk`（含换行）、再 `agent_thought_chunk`、再来 `agent_message_chunk` → 思考行插在回答中间；思考行是思考组，它**下方**（更早的续行）仍是 `AgentShellAI`，上方新块的 `[AI]` 行也是——回答色不因思考行插入而丢失
  - `visual_reopen_clears_syntax`（三审新增）：先手工 `syntax match AgentShellAI "^\[AI]"`（模拟旧版本留下的 match），再 `:AgentOpen` → `syntax list AgentShellAI` 只有 1 个定义、且是 region
  - `visual_fold_marker_concealed`：conceal 在 headless 下测不到效果，`synIDattr(id, conceal)` 也不存在（三审复测返回空串）。断言三件可测的：标记字符的 `synID` 是 `AgentShellFold`；窗口上下文里 `execute('silent syntax list AgentShellFold')` 的输出含 `conceal`；窗口 `conceallevel == 2`。buffer 文本里标记仍在
  - `visual_turn_separator`：一轮正常结束后 buffer 里「轮次结束」行之前一行是 `──────`
  - `visual_turn_separator_on_cancel`（扫地僧 Major 1）：慢轮次中途 `Cancel()` → 「轮次已取消」行之前一行是 `──────`；**且流式块已收尾**——取消之后到达的输出不拼接进被取消的回答（对照：取消前先断言流式块是开着的）
  - `visual_turn_separator_not_on_send_fail`：`SendRaw` 失败（`protocol.Stop` 后发）→ 不加分隔线
  - `visual_turn_separator_not_on_error`（扫地僧 Minor 6）：prompt 请求收到 JSON-RPC error 响应（`MOCK_STEER=queued_reject`）→ 「请求失败」行附近没有新增的 `──────`
  - `visual_turn_separator_not_on_stop`（五审 m2）：慢轮次进行中 `AgentStop` → buffer 里没有新增的 `──────`
  - `visual_plan_all_entries`：plan 两条 → 恰两行，`✔` 与 `▶` 各一
  - `visual_code_fence`：**围栏在首行**（评审 W6）。一个 chunk 含四个换行（`split` 保留尾空段 → 创建 5 行）：开围栏、`print(1)`、闭围栏、`after`、空行；开围栏拆成两个 chunk 到达。期望：首行（`[AI]` + 开围栏）**不带**代码前缀；`print(1)` 带；闭合行 **不带**；`after` **不带**（闭合时已翻回去）
  - `visual_code_fence_unterminated_last_line`（三审新增）：围栏未闭合、最后一行不带换行就 `EndTurn()` → 那一行**带**代码前缀（design D6「末行悬空」）；下一轮的普通行不带
  - `visual_code_fence_survives_interrupt`（五审 M1，照 `t/probe_visual3d.vim`）：`agent_message_chunk`「intro / 开围栏 / print(1)」→ `usage_update` 打断 → `agent_message_chunk`「print(2) / 闭围栏 / after」→ `print(2)`（新块首行 `[AI] ` 之后）**带**前缀；闭合行**不带**；`after` **不带**
  - `visual_code_fence_interrupt_then_more_code`（五审 M1）：同一打断之后只来「print(2)」不带换行就 `EndTurn()` → `print(2)` 带前缀（打断时 `in_code` 保留，末行悬空补回填才认得它在围栏内）
  - `visual_code_fence_reset_on_turn_end`：围栏未闭合就结束 → 下一轮的普通行不带 `│ `
- [x] 4.2 挂进 `t/run.sh`：`vim -Nu NONE -n -es -S t/test_visual.vim -c 'qa!' || true` **紧跟** `cat /tmp/as_visual_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null`——其余测试都有这一行，漏掉新断言不进汇总、`grep FAIL` 失效。结果文件名 `/tmp/as_visual_result.txt`；run.sh 开头的 `rm -f` 不用改（它只清登记表）

## 5. 回归与对账

- [x] 5.1 **基线不写死数字**（实现前实跑 478/0；实现后全量 **544/0、TEST OK**；`test_user_echo` 的间歇红在 `main@HEAD` 上同样复现 4/4——与本 change 无关）：实现前在未改动的树上实跑一次 `./t/run.sh` 并记录 PASS/FAIL。已知既有间歇红：`test_user_echo.vim` 的 `echo_queue_not_until_dequeue` / `echo_dequeue_after_prev_turn`（`test_steer_modes` 的 queued case，时序敏感、与机器负载相关——同一棵树我跑 478/0，扫地僧跑 3 次都是 476/2）。**与本 change 相关的文件**（`test_protocol_session` / `test_stream_newlines` / `test_cancel` / `test_perm_option`）**必须 0 FAIL**；全量两连跑后红的断言逐条判断是语义变更还是回归——**不许直接改断言**。间歇红另开 change 修，不在此处顺手修。分隔线这一项已实测零破坏；计划多行（核对 `plan_update_rendered`）与代码块缩进（核对 `test_stream_newlines.vim` 的续行原文匹配——mock 消息不含围栏，预期不受影响）实现后各自再跑一次全量
- [x] 5.2 突变验证（副本的 `t/` 目录）——**13 项：11 项按预期红（目标红 + 对照绿 + 行数不减），2 项实测不可观测（⑦ / ⑩，原因见下）**。第一轮跑出 5 项 BAD，暴露并补上了 5 个测试缺口：① 第一个边界前没有 region（加引导回答）；⑤ 对照选错；⑦ 见下；⑧ 悬空测试数据带了尾换行（走的是正常路径）；⑩ 见下：
  - ① `AI` 的 end 模式去掉某一个级别 → `visual_level_then_ai_no_leak` 红
  - ② 去掉 `conceallevel` → `visual_fold_marker_concealed` 红
  - ③ 去掉 `Separator()` 调用 → `visual_turn_separator` 与 `visual_turn_separator_on_cancel` 都红
  - ④ `EndTurn()` 不复位 `in_code` → `visual_code_fence_reset_on_turn_end` 红
  - ④b **把 `EndStream()` 改回复位 `in_code`（每块复位）** → `visual_code_fence_survives_interrupt` 红（`after` 被当成代码）、`visual_code_fence_interrupt_then_more_code` 红
  - ⑤ `plan` 只取 `entries[0]` → `visual_plan_all_entries` 红
  - ⑥ **把 `Separator()` 挪进 else 分支（只在正常结束加线）** → `visual_turn_separator_on_cancel` 红、`visual_turn_separator` 不红
  - ⑦ 去掉 `syntax clear` → **实测不可观测**：region 已存在时再 `syntax match` 同名，Vim 不产生第二个定义（`syntax list` 仍 1 个）——「match 与 region 同名并存」是三审在 `syntax clear AgentShell*` 无效（见 1.2）的前提下误读的叠加态。`ClearOwnSyntax` 保留为防御（防真实插件重载时旧版本的 match 残留），但当前夹具造不出可观测差异；`visual_reopen_clears_syntax` 钉的是「重开只剩 1 个定义、无 `xxx match`」
  - ⑧ 去掉末行悬空的补回填 → `visual_code_fence_unterminated_last_line` 红
  - ⑨ **把 start 的 `\%( …（思考中）\)\@!` 去掉**（同时保持思考行 match 在 region 之后）→ `visual_think_line_excluded_from_region` 的「思考行后的裸续行」断言红；`visual_think_mid_answer` 不红（真实顺序下思考行在回答中间，不靠 start 排除）
  - ⑩ `Separator()` 里去掉 `EndStream()` → **实测不可观测**：stopReason 分支之后紧跟的 `BusyClear()` → `EndTurn()` 也会收流式块，两者之间只隔一行 `Log('ACP')`——迟到 chunk 落点相同。`Separator()` 里的 `EndStream()` 是「分隔线写在收尾之后」的顺序保证（design D3），保留；真实流程由 `BusyClear()` 兜底

## 6. 评审、verify 与归档

- [x] 6.1 初评 3B/8W、复审 2B、三审、扫地僧四审（3 Major / 7 Minor）、**扫地僧五审（1 Major / 5 Minor）**已全部落位。五审的实质修正：**围栏状态跨流式块保留**（`EndStream()` 不复位、新增 `EndTurn()` 只在轮次结束 / 会话切换调——每块复位会让打断后的闭合围栏误翻转，探针实证）；思考行的真实到达顺序是「回答续行 → 思考行 → 后续续行」；基线不写死数字（`test_user_echo` 有既有时序间歇红）；`:AgentStop` 出口补进 scenario；`│ ` 是 end 清单规则的例外。四审的实质修正：取消路径也要分隔线（两条文案共用）；思考行靠 start 排除、不靠定义顺序；「着色不改文本」的唯一例外写进 spec，并对「流式消息拼接渲染」补 MODIFIED；`USE` 计数 5 → 6（漏了 `render.vim` 内部的调用）；error 出口显式列出不加分隔线；`conceallevel` 与 `g:agent_shell_highlight` 同进同退；纯 syntax 的围栏 region 实测否决；基线 457 → 478
- [x] 6.2 verify 三维 → archive → 合并 spec delta（只有 chat-ui：MODIFIED 两条——「tool_call 折叠块」「流式消息拼接渲染」；ADDED 四条——「语义着色」「轮次分隔」「计划完整呈现」「代码块缩进」）→ README（视觉分层一节）。**verify 实测**：Completeness 21 项 / 19 完成（余 2 项即 6.2 / 6.3 本身）；Correctness 6 requirement 均有代码证据、**24/24 scenario 全有具名断言**、MODIFIED 的真源既有场景零丢失；Coherence design D1–D7 **21/21 条契约对上代码**。归档后真源 50 req / 204 sc（chat-ui 9→13 req、31→47 sc）
- [x] 6.3 提交 → push → CI 绿（PR #1 以 merge commit 并入 main，`de6aa22`；PR 与 main 两次 CI 均 Vim 9.1 + 9.2 双绿）。**发版与否另问**（行为变更 → minor）。发版说明要如实写：**计划多行与代码块缩进未在真实 agent 上验证**（两个真实桥都没触发过计划类工具、样本里也没有围栏代码块）
