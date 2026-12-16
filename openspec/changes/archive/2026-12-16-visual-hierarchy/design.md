# Design: visual-hierarchy

## Context

渲染层的现状（对照代码，2026-12-14 写、2026-12-15 三审逐条实测）：

```vim
def SetupHighlight(win: number)        # 窗口局部 syntax
  win_execute(win_getid(win), [
    'syntax match AgentShellYou  "^\[你]"',   # ← 只匹配标签本身
    'syntax match AgentShellAI   "^\[AI]"',
    'syntax match AgentShellTOOL "^\[TOOL]"',  # ← 幽灵：真实文本是「▸ TOOL …」，从未匹配上
    …
  ])
  for h in hl                            # 链接到 Vim 通用组
    execute 'highlight default link AgentShell' .. h
  endfor
enddef
```

- **唯一的日志入口**：`Log(kind, text)` → `LogLines([$'[{kind}] {text}'])` → `appendbufline` 插在分隔线前、`input_lnum += len(rows)`。没有分级、没有轮次概念
- **级别全集是 17 种**（2026-12-15 逐个数，**含 `render.vim` 内部不带 `render.` 前缀的 `Log()` 调用**——只数 `render.Log(` 会漏 4 处：`PLAN` `CMD` `USE` `AI` 各一；扫地僧纠正）：**14 种有静态调用**——`SESS`(31：`session.vim` 12 + `sessions.vim` 19) `ERR`(15) `STEER`(12) `DIFF`(12：全在 `diff.vim`) `IMG`(9) `QUEUE`(8) `UI`(7) `ACP`(7) `MODE`(6) `USE`(6：`session.vim` 5 + `render.vim` 1) `PERM`(5) `CTX`(5) `RPLY`(2：全在 `replay.vim`) `CFG`(2)；**3 种条件触发**——`PLAN`（plan update，`render.vim` 内部）、`CMD`（available_commands_update，`render.vim` 内部）、`LOG`（stderr 非错误行，`session.vim` 的 `Log(kind, line)` 动态传入）。**级别表要跨模块**：`DIFF` / `RPLY` / `SESS` 的一部分不在 `session.vim`——实现时别只扫一个文件。另有 3 处 `LogLines()` 直调绕过 `Log()`：`EchoUser`（`[你]` / `[你·STEER]`）、`RenderToolCall`（`▸ TOOL`）、`ContextChanged`（`[CTX]`）。另有一个 **`TOOL` 只出现在 syntax 里、零调用**——是幽灵，不进级别表
- **agent 回答只有首行带 `[AI]`，续行是裸的**（`StreamChunk` 里 `appendbufline(b, stream_lnum - 1, segs[i])`）——这是「回答看起来和日志一样」的根源。实测：首行 `AgentShellAI`，续行 `NONE`。**思考标记行 `[AI] …（思考中）` 是 `Log('AI', …)` 写的**（`render.vim:157`）——同一个 `[AI]` 标签既标回答、又标思考，两者只差行首那几个字
- **工具块摘要行 `▸ TOOL …` 现状是 `NONE`**：不以 `[` 开头，现有 syntax 又写错了模式。它和它的 `  <content>` 续行、`«/as»` 闭合行，整套都默认色
- **三个行号锚**：`input_lnum`（分隔线）、`stream_lnum`（流式块当前末行）、`tool_blocks`（各工具块摘要行）。`ContextChanged` 原地替换时要三个一起调
- `SetupWindow` 设了 `foldmethod/foldmarker/foldlevel`，**没设 `conceallevel`**（实测 `0/`）——`«as»` 标记露在摘要行末尾
- `Update()` 的 `plan` 分支**只取 `entries[0]`**。**真机零样本**：`t/replay/claude-full.jsonl` 里没有 plan update（两个真实桥都没触发过计划类工具）——形态只能以 ACP 规范 + mock 为准
- **真实 claude 的 `agent_message_chunk` 是合并后的整条**（样本里 1 条消息 = 1 个 chunk），围栏代码块也**零样本**——D7 的流式拆分场景只能靠构造
- **mock 的轮次末尾顺序**：正常结束是 `usage_update`（先于 stopReason 响应）→ `stopReason` 响应，此时 `EndStream()` 已调、`stream_lnum == 0`；**取消则不发 `usage_update`**（`mock_agent.py:168-180`）——`stopReason=cancelled` 到达时流式块**常还开着**。真实桥是否发 usage 同样不受协议保证
- **`HandleResponse` 的 stopReason 分支有两条文案**（`session.vim:954-958`）：`cancelling || stop ==# 'cancelled'` → 「轮次已取消」，否则「轮次结束」。两者都在 `BusyClear()` 之前

## Goals / Non-Goals

**Goals**：一眼分清谁在说话；日志分主次；轮次有边界；折叠标记不露；计划完整显示；代码块缩进。

**Non-Goals**：权限请求的呈现与答复（已由 `fix-perm-option-id` 修正确性；醒目区块另起 change）；代码块语法高亮；完整 markdown 渲染；图标；改任何 `[标签]` 文本；硬编码颜色；popup 预览 / 可搜索列表。

## Decisions

### D1：整行上色用 `syntax region`，不用 text property

```vim
" 回答：从 [AI] 行首开始——但排除思考行——到「下一个标签行 / 工具块 / 分隔线」之前
syntax region AgentShellAI start=/^\[AI\]\%( …（思考中）\)\@!/ end=/^\ze\[\(你\|ACP\|…\)/
```

- **实验实证（2026-12-14，三审复测一致）**：`syntax region` + `end=/^\ze\[…/` 能把 `[AI]` 之后的**裸续行**整段染上（实测续行首列与第 3 / 5 列都是 `AgentShellAI`），在下一个标签行正确断开
- **思考行的真实到达顺序**（扫地僧五审 m3）：`agent_thought_chunk` 走 `Log('AI', …)`、**不调 `EndStream()`**——`LogLines` 插在分隔线之前，所以思考行落在**开着的流式块之上**：真实顺序是「回答续行 → 思考行 → 后续续行」，不是合成的「思考行 → 裸续行」。两种顺序 syntax 都成立（按行首静态匹配）：真实顺序钉「思考行插在回答中间不截断回答色」，合成顺序钉 start 排除——测试两种都覆盖
- **start 排除思考行**（扫地僧 Major 2 的改良，实测）：`[AI] …（思考中）` 与回答首行同以 `[AI]` 开头，只靠「思考行 match 定义在 region 之后」这条顺序契约来分——契约一破，region 就从思考行起跑、把它后面的裸续行也吞进来。把 start 写成 `^\[AI\]\%( …（思考中）\)\@!`（`\@!` 负向断言），region 根本不从思考行起跑。**实测**：思考行 match 故意定义在 region **之前**（最坏顺序），思考行仍是 `AgentShellThink`、其后的裸续行 `NONE`、下一行真正的 `[AI]` 回答正常染色——顺序不再是契约
- **为什么不用 text property**：①`prop_add` 依附在字符位置上，`appendbufline` / `setbufline` / 删除行之后要跟着维护——和三个行号锚是同一类问题，再叠一层；②`syntax` 是窗口局部的、由 colorscheme 驱动、**不改变 buffer 内容**——所有以 `getbufline` 取文本的断言不受影响；③有窗口时可测（`synID`）
- **end 模式必须由一份清单生成，不能手写**：新加一种日志忘了加进 end，回答的颜色会「漏」到后面的行上。清单就是 D2 的级别表——`syntax` 命令由代码从级别表拼出来
- **end 清单的完整成员**（评审 W3 / W4 + 三审）：
  1. 全部日志级别（17 种，含容易漏的 `PLAN` `CMD` `LOG`）
  2. 用户消息 `[你]` **与转向回显 `[你·STEER]` / `[STEER]`**——不经过 `Log()`，但回答必须在此断开，否则 AI 吞掉下一条转向回显
  3. **工具块摘要行 `▸ TOOL`**——不以 `[` 开头；不在 end 里的话 AI region 会跨过整个工具块（三审反证：把 end 改成只有 `[你]`，`▸ TOOL` / `  out` / `«/as»` 全被染成 `AgentShellAI`）
  4. **工具块闭合行 `«/as»`**——同上，它也不以 `[` 开头。region 在 `▸ TOOL` 已断，这一条是双保险：工具块若因任何原因与回答不相邻（例如中间插了一条日志），闭合行不能被后面的 region 捡走
  5. 分隔线 `── input ──` 与轮次分隔线 `──────`
- **代码里怎么拼**：级别表（17 个）+ 一份固定的「非标签行」清单（`[你]` `[你·STEER]` `[STEER]` `▸ TOOL` `«/as»` `── input ──` `──────`）——两处紧挨着定义，测试 `visual_level_then_ai_no_leak` 遍历合并后的全集
- **只在本插件写入的行之间断开**，不用泛化的 `^\[`：agent 回答正文里以 `[` 开头的行（markdown 链接、数组字面量）不该截断回答。代价是新加一种「非标签开头」的行类型时必须同步 end 清单——用测试钉住。**唯一的例外是代码行 `│ `**（D6）：它也不以标签开头，但**不进 end 清单**——代码行是回答的一部分，要留在 AI region 内由 `contains=` 染色。规则准确的说法是：新加一种「与回答并列」的行类型才进 end 清单；「回答内部」的行类型走 `contains=`
- **工具块自己的着色**（三审新增）：`▸ TOOL` 摘要行一条 match（`Special`，原来给幽灵 `TOOL` 的组改到这里），**必须 `contains=AgentShellFold`**（实现期实测）：它的 match 从行首吃到行尾，会把摘要行末尾的 `«as»` 一并抢走——`Fold` 定义在后也赢不了（读到 `AgentShellTOOL`）；`  <content>` 续行与 `«/as»` 闭合行**不单独着色**——它们是 `AgentShellFold` 的邻居，默认色正好与回答的 `String` 色区分开。**不把工具块做成 region**：折叠块展开 / 收起不改变 buffer 文本，做 region 的收益只是续行染色，而续行以两个空格开头、与回答续行（裸的）在文本上无法稳定区分

### D2：日志分三层，17 种级别全部归层

| 层 | 高亮组（链接到） | 级别 | 含义 |
|---|---|---|---|
| **重要** | `WarningMsg` / `ErrorMsg` / `Todo` / `Title` | `ERR` `PERM` `DIFF` `SESS` | 用户必须看到的 |
| **普通** | `Identifier` / `Statement` / `Special` / `ModeMsg` | `STEER` `QUEUE` `CTX` `IMG` `MODE` `RPLY` `CFG` `UI` `PLAN` | 状态变化 |
| **噪音** | `Comment` | `ACP` `USE` `CMD` `LOG` | 协议细节、用量 |

- **按级别分层，不按调用点细分**：`SESS` 既有「已恢复会话」也有「序号无效」，`DIFF` 既有「待审查」也有「已接受」。要按调用点区分，`Log()` 得加一个 `weight` 参数、且渲染时得让同一标签呈现不同颜色——而 syntax 是按文本静态匹配的，不改文本做不到。**改文本与「`[标签]` 是稳定 API」冲突**，所以不做：`SESS` / `DIFF` 各整体归「重要」层。代价是「序号无效」这类提示会比理想的亮一点——接受
- **`SESS` 归「重要」而不是「普通」**（三审修订）：初稿把它放普通层，但 proposal 自己的问题表把「已恢复会话」列为「用户该看到的却反而是默认色」——它正是要修的样本。31 处调用里绝大多数是会话切换 / 恢复 / 待切换的提示，是用户主动操作的结果
- **`UI` 留在「普通」层**（三审维持初稿，但记录异议）：7 处调用全是用户按键的直接反馈（「序号无效」「取消请求已在进行中」「当前没有挂起的权限请求」……）。按理这是最该醒目的一类；但它的组名是 `UI`、语义是「界面提示」，放重要层会让「重要」层膨胀。**实现后看真实观感再定**——若觉得不够醒目，改一行归层即可，级别表是唯一来源
- **着色对象是整行**：`syntax match AgentShellXXX "^\[XXX\].*"`（`.*` 吃到行尾）。续行类（见 D1 的 `AI`）用 region
- **思考行靠 start 排除，不靠定义顺序**（评审 W2 提出顺序契约，扫地僧 Major 2 指出它是结构性脆弱，三审实测后改良）：原先的契约是「思考行 match 必须定义在 region 之后」，实测它一破就**不只是思考行自己丢色**，后面的续行也被吞。现在 region 的 start 已排除思考行（见 D1），定义顺序不再影响结果。`SetupHighlight` 仍按固定顺序写（**各级别 match → AI region → 思考行 match → 代码行 match**）——为了可读，不再为了正确
- **代码行与思考行都必须在 `contains=` 里且 `contained`**（这条仍是契约，实现期实测）：`AgentShellCode` 只放进 AI region 的 `contains=` 才会在回答内部生效。**思考行同理**：真实到达顺序下思考行落在**上一个** region 的内部（思考行插在回答中间），而 region 的优先级高于 match——`AgentShellThink` 若是非 contained 的独立 match，会被整段回答色盖住（读到 `AgentShellAI`）；改成 `contained` 并进 `contains=` 后读到 `AgentShellThink`。合成顺序（思考行后跟裸续行）下它是 `NONE`——那个形态真机不存在，测试只断言「不是 AI 色」
- **`syntax sync fromstart`**（实现期实证）：聊天 buffer 是追加式的小 buffer，默认的「从光标倒找同步点」在 `-es` / 无视区时读不到后面区域的高亮（`synID` 返回 0——直接跳到中间某行读是 `NONE`，从第 1 行预热只对第一个 region 有效）。`fromstart` 让每一行立即按最新 syntax 着色；首次开窗、`:AgentOpen` 重开时靠后的历史行也因此立即正确——不只是测试需要
- **定义前先 `syntax clear AgentShell*`**（评审 W5，三审把因果改准）：Vim 对**同类型**（match↔match / region↔region）的同名重定义是**替换**——实测现状两次 `:AgentOpen` 后 `AgentShellAI` 只有 1 个定义，现有代码的重复调用是安全的。**但 match 与 region 是不同类型的 syntax item，同名不互相替换、会并存**：实测先 `syntax match AgentShellAI` 再 `syntax region AgentShellAI`，`syntax list` 里两个都在，**旧的 match 仍按优先级抢走首列**（`[ACP]` 行被染成 `AgentShellAI`）。本 change 恰好把 `AgentShellAI` 从 match 改成 region——**插件重载 / 不重启 Vim 就 `:AgentOpen`** 时，旧 match 已在窗口里，新 region 直接叠上去就是并存的形态。所以 `SetupHighlight()` 开头必须 `syntax clear AgentShell*`（实测 clear 后 `synID` 立即归零）。**`syntax clear AgentShell*` 是无效写法**（实现期实证，三轮评审都没抓到）：带通配符时 Vim 把参数当**高亮组名**找（`:h :syn-clear`——`syntax clear {group}` 清的是链接到该组的项），本插件的项链接到 `String` / `Comment` 等通用组，于是报 `E28`、**一项都不清**（实测 `total=25` 纹丝不动）。三审「clear 后 `synID` 立即归零」与「match 与 region 并存」两个读数都是在 clear 无效的前提下误读的叠加态。**有效写法**：`ClearOwnSyntax()` 从 `syntax list` 取出全部 `AgentShell*` 项名，逐个按名清（实测 25 → 0）。它清掉之后「并存」就不再出现——region 已存在时再 `syntax match` 同名，Vim 不产生第二个定义。`ClearOwnSyntax` 保留为防御（真实插件重载时旧版本的 match 先于新 region），**每个高亮组只定义一次**
- **噪音层默认暗色，不折叠**：折叠会让行号在「展开 / 收起」间变化，牵动三个锚。`g:agent_shell_noise_fold` 留作后续（本 change 不做）

### D3：轮次分隔

- **在哪加**：`session.vim` 在 `stopReason` 到达处（`HandleResponse` 的轮次结束分支）。分隔线用 `render.Separator()`（新 export），画成 `──────`，高亮 `NonText`。**调在 `if was_cancelling || …` 之前、两条文案共用**（扫地僧 Major 1）：取消（`stopReason=cancelled`）也是一轮结束——被取消的回答与下一轮之间同样需要边界，且取消路径常是流式块还开着的那条（mock 取消不发 usage），最需要 `EndStream()`。只写在 else 分支会让取消轮次无边界、且 spec 的「取消的轮次同样分隔」没有实现
- **为什么不在 `BusyClear()` 里加**：`BusyClear()` 有三处调用（prompt 错误 / stopReason / `SendRaw` 失败），`SendRaw` 失败那条不是「一轮结束」的语义
- **分隔线增加行数**：走 `LogLines` → `input_lnum += len(rows)`，锚自动跟上。**`Separator()` 内部必须先调 `EndStream()` 再写线**（幂等，多调无害）：正常结束时 mock 与真实 claude 样本都是 `usage_update` → `stopReason`，`stream_lnum` 已为 0；**但取消路径不是**（mock 取消不发 usage，流式块还开着），且任何桥都不受协议保证——不能依赖调用顺序。`EndStream()` 里 D6 的「末行悬空」补回填会在这里一并完成
- **`BusyClear()` 在 `Log('ACP')` 之后**：分隔线与「轮次结束」行写在 `BusyClear()` 之前，`ScheduleDequeue()` / `RunDeferredSwitch()` 都在之后——出队的新一轮 `EchoUser` 插在分隔线**之下**，时序正确
- **首轮之前、Stop 后的残留**：会话加载 / 新建会话时已有 `[SESS] ── 新会话 ──` 之类的行，不另加线

### D4：折叠标记隐藏

- `SetupWindow` 加 `setlocal conceallevel=2 concealcursor=n`；`syntax match AgentShellFold "«as»\|«/as»" conceal`
- **conceal 在 headless 下测不到效果**（初评 B3），`synIDattr(id, 'conceal')` 也**不存在**（三审复测：返回空串）。可测的替代：窗口上下文里 `execute('silent syntax list AgentShellFold')` 的输出含 `conceal`（三审实测：`AgentShellFold xxx match +«as»\|«/as»+  conceal`）+ 标记字符的 `synID` 是 `AgentShellFold` + 窗口 `conceallevel == 2`
- **只在有窗口时生效**（`SetupWindow` 本来就是窗口局部）；headless 无窗口 → `getbufline` 的文本里标记还在（与 spec「折叠不可用降级」一致）
- `concealcursor=n`：**normal 模式下光标所在行也隐藏**（Vim 文档：concealcursor 列的是「光标行**也可以**隐藏的模式」）；insert 模式下光标行不隐藏——用户在输入区打字时看得见。要「任何模式下都不隐藏」是空串，但那样在历史区移动时标记会闪出来——聊天窗里 `n` 是合理值
- **`conceallevel=2` 下 `«/as»` 独占的那一行显示为空行**（`3` 才会整行隐藏，但 3 会让所有「整行被 conceal」的行消失）。每个折叠块下方多一个可见空行——那一行本来就存在，只是从显示标记变成显示空
- **`conceallevel` 是窗口局部选项**：`SetupWindow` 每次都设，用户手动 `setlocal conceallevel=0` 后再 `:AgentOpen` 会被改回——可接受（与 `foldmethod` 同一行为）
- **与 `g:agent_shell_highlight = 0` 的交叉**（扫地僧 Q4）：关掉高亮时**不设 `conceallevel`**。聊天 buffer 是 `nofile`、本插件独占（`buftype` + 自定义 syntax），别的插件在它上面放 conceal 语法的可能性很低——但 `conceallevel=2` 对窗口内**所有**带 `conceal` 的语法生效，不是只对本插件的。关掉高亮 = 用户明确说「别动显示」，那就连 conceal 一起别动——`conceallevel` 显式清回 0（窗口可能是上一轮开着高亮时留下的），并且**同样先 `ClearOwnSyntax`**（窗口里可能留着上一轮开着高亮时的定义）。两个选项同进同退，行为最可预测

### D5：计划多行（原 D6）

- `plan` 分支渲染全部 entries，每条一行：`✔ 已完成` / `▶ 进行中` / `○ 未开始`（status `completed` / `in_progress` / 其他）。首行 `[PLAN] ` 前缀，续行 `      ` 缩进对齐（6 个空格 = `[PLAN] ` 的宽度）
- **再次收到 plan 时**（agent 更新进度）：旧行还在，新行追加——与现在「每次打一条」一致，不做原地更新（原地更新要维护锚，收益小）
- **真机零样本**：两个真实桥都没触发过计划类工具，`t/replay/claude-full.jsonl` 里没有 plan update。形态以 ACP 规范 + mock（`entries=[{content, status}]`）为准；status 的枚举只认 `completed` / `in_progress`，其余一律 `○`
- 既有断言 `\[PLAN\]` 只有 1 条，匹配的是首行文本，不受影响

### D6：代码块缩进（不做语法高亮）——「回填」方案（原 D7）

**难点**：流式到达。一个 chunk 可能只含半行（第一个 chunk 给了 `` ` ``、第二个才补齐 ``` ```），**行创建时判断不了它是不是围栏行**。而闭合的围栏行本身**不该**带代码前缀。

**方案：行结束时回填**。

```vim
var in_code = false      # 当前是否在围栏内
var code_pend = 0        # 等「行结束」再决定要不要加前缀的那一行（0 = 无）

# StreamChunk 里，每遇到一个 \n（即上一行结束了）：
#   ① 取刚结束的那一行 line
#   ② **先剥掉行首的 "[AI] " 前缀**（只有流式块的首行有）再判断
#   ③ 剥完以 ``` 开头 → in_code = !in_code；该行**不加**前缀
#   ④ 否则若 in_code → setbufline 给该行加前缀 "│ "（加在 "[AI] " 之后，不在最前面）
# 新行创建时不加任何前缀
```

- **首行的陷阱**（评审 W6）：agent 的回答常以代码块开头——首行是 `[AI] ```python`，**行首是 `[AI]` 不是反引号**。不处理的话：首行不翻转 `in_code` → `print(1)` 不缩进；闭合行 ``` 反而翻转 → 之后的 `after` 被错误加前缀
- **判断总是基于完整的行**——不管围栏行是怎么分几个 chunk 到达的
- **代码行的前缀加在 `[AI] ` 之后**（`[AI] │ print(1)`），续行是裸的、前缀在最前（`│ print(2)`）。`AgentShellCode` 的匹配要覆盖两种：`^\[AI\] │ ` 与 `^│ `
- **围栏行（开 / 闭）都不带前缀**；只有围栏**之间**的行带
- **回填的是哪一行**（复审纠正）：`segs[0]` 结束时 `stream_lnum` **还没自增**，回填的就是 `stream_lnum` 本身；`segs[i>=1]` 自增之后回填的也是 `stream_lnum` 本身。**循环里不要用 `-1`**——那只在「循环结束后相对最终值」成立
- **当前行（最后一段）还没结束**：它后面没有换行，回填要等**下一个 chunk** 带来换行时才做
- **`split(text, "\n", true)` 保留尾空段**：含 4 个换行的 chunk 实际创建 **5** 行（末尾多一个空行）——测试的期望行数按此算
- **回填只改本行内容、不改行数**——三个锚不受影响
- **围栏状态跨流式块保留，只在轮次结束 / 会话切换时复位**（扫地僧五审 M1——初稿写「`EndStream()` 复位」是错的）：`EndStream()` 有 9 处调用，其中 7 处是**轮次中间**的块边界（`EchoUser` / plan / tool_call / commands / usage / 回放抑制），只有 `BusyClear()`（轮次结束）与 `ResetSessionState()`（会话切换）两处是真正的边界。若每块都复位，围栏开着时被 usage / tool_call 打断 → 复位 → agent 之后发来的**闭合围栏行**被当成开围栏 → `in_code` 再次翻转 → 其后的普通行被错误加前缀直到轮次结束。**探针实证**（`t/probe_visual3d.vim`，真实 `render.Update` 回放）：`intro / \`\`\`python / print(1)` → `usage_update` 打断 → `print(2) / \`\`\` / after`——每块复位下 `after` 会被当成代码。真实流量里 usage 确实夹在消息中间（pi 的 steering 样本：`usage_update > agent_thought_chunk×N`），这条路径真机可触达
- **实现：拆成语义不同的两个函数**。`EndStream()` 只收流式块（`stream_lnum = 0` + 末行悬空的补回填），**保留** `in_code` / `code_pend`；新增 `EndTurn()` = `EndStream()` + 复位 `in_code` / `code_pend`，**只在 `BusyClear()` 与 `ResetSessionState()` 两处调用**（替换那两处的 `render.EndStream()`）。render.vim 内部的 6 处与回放抑制那 1 处继续调 `EndStream()`。既有测试直接调 `EndStream()` 的两处（`test_ctx_stream_anchor` / `test_scroll_follow`）行为不变。打断之后新开的流式块**首行带 `[AI] `**——它本身可能就是代码行（探针里的 `[AI] print(2)`），回填先剥 `[AI] ` 再判断，所以能正确加上前缀
- **末行悬空**（三审新增）：回答以围栏内**未换行的最后一行**结束时（chunk 不以 `\n` 结尾——真实 claude 的合并整条消息就常常这样），那一行的回填**永远不会发生**（没有下一个 chunk 带换行来触发）。`code_pend` 标记「有一行等回填」，**每次 `EndStream()`**（含轮次中间的打断）时若 `in_code && code_pend > 0` 补做一次回填。不做的话代码块的最后一行会裸着。补回填只改那一行、不动 `in_code`——打断后 agent 继续输出时围栏仍然开着
- **底色**：代码行是裸续行，行首就是 `│ `。`syntax match AgentShellCode "^\[AI\] │ .*"` 与 `"^│ .*"` 链接 `CursorLine`，**放进 D1 的 `AI` region 的 `contains=` 里**（三审实测：放进 `contains=` 后 `│ print(1)` 行是 `AgentShellCode`、其余仍是 `AgentShellAI`），优先于整段的回答色
- **为什么不是「每块复位 + 上一块在围栏内结束」标志**：扫地僧提的备选。状态本身就能当那个标志——保留 `in_code` 跨块比再加一个布尔更直接，也不需要在下一块首行做特判
- **为什么不用纯 syntax 的围栏 region**（试过，实测否决）：设想是 `syntax region AgentShellCode contained matchgroup=AgentShellFence start=/```/ end=/^```/` 放进 AI region 的 `contains=`——不改一个字的 buffer 文本，spec「着色不改文本」就不会有例外。**实测不成立**：`contained` region 的 `end` 只认自己的闭合模式，**不受外层 region 的 end 约束**——未闭合的围栏会一路越过 `[PERM]` 日志行和下一条 `[AI]` 回答（探针里 `[PERM] p` 与 `[AI] unclosed` 都被染成 `AgentShellCode`）；而 agent 不闭合围栏就结束恰恰是要兜的情况。syntax 没有状态机，兜不住「跨 region 的未闭合」
- **与 spec「着色不改变 buffer 文本」的关系**（扫地僧 Major 3）：回填会写 `│ ` 进 buffer，这是**实打实的文本改动**，不能靠 design 解释过去——spec 层面解：「语义着色」requirement 把围栏代码段明示为**唯一例外**；代码前缀是「代码块缩进」requirement 定义的行为，并且对既有「流式消息拼接渲染」补了 MODIFIED（定型行可被回写、不改行数）。归档时两条都会并进真源
- **既有断言的连带**：回写改变的是回答的续行原文。既有测试若按原文匹配回答续行（`test_stream_newlines.vim` 等）**只在内容含 ``` 时受影响**——mock 的消息不含围栏，预期不受影响；实现后跑全量核对

### D7：三个行号锚的影响清单（原 D8）

| 改动 | 增加行数？ | 对锚的影响 |
|---|---|---|
| 整行上色（syntax） | 否 | 无 |
| 轮次分隔线 | **+1** | 走 `LogLines`，`input_lnum` 自动跟上；`tool_blocks` 里**已存在的**块在其上方，不受影响 |
| 计划多行 | 从 1 行变 N 行 | 同上 |
| 代码块缩进 | 否（只加前缀） | 无；但 `stream_lnum` 的续行内容变了——**既有断言若匹配回答的续行原文要核对** |

**`ContextChanged` 原地替换 `[CTX]` 块时三个锚都要调**（既有设计依赖）——本 change 不碰它。计划块变高后在 `[CTX]` 之上插入，`[CTX]` 块的「下方行号」计算不受影响。

**测试侧的连带**（三审实测）：`t/test_perm_option.vim:189 / :206` 用 `s:sep - 3` 的相对窗口找「当前没有挂起的权限请求」——曾担心每轮多一条分隔线会把它挤出窗口。**实测不成立**：在副本里打上分隔线后 `test_perm_option` 21/21 绿，**全量 478/478 绿、0 FAIL**（`./t/run.sh`）——分隔线落在「轮次结束」行之前，提示行仍是分隔线之上的倒数第 1 行。**分隔线这一项对既有断言零破坏**；计划多行与代码块缩进两项实现后要各自再跑一次全量

**基线口径**（扫地僧五审 m1）：上面那次是 478/478，我在未改动的树上复跑也是 478/478；但扫地僧同一棵树连跑 3 次都是 **476 PASS / 2 FAIL**——红的是 `test_user_echo.vim` 的 `echo_queue_not_until_dequeue` / `echo_dequeue_after_prev_turn`（`test_steer_modes` 的 queued case），是既有的时序敏感间歇红（v0.6.1 发版时对照实验确认非新引入，与机器负载相关）。**基线不写死数字**：实现前实跑一次并记录；与本 change 相关的文件（`test_protocol_session` / `test_stream_newlines` / `test_cancel` / `test_perm_option`）必须 0 FAIL；间歇红另开 change 修，不在此处顺手修

## Risks / Trade-offs

- **syntax 的 end 清单漏项**：由 D1 的「从级别表生成」兜住。**加一条测试**：每一种级别后面跟一个 `[AI]` 回答，回答的颜色不能漏到下一行
- **`conceal` 与用户的 `conceallevel` 冲突**：只设窗口局部，不影响别的窗口；关掉高亮（`g:agent_shell_highlight = 0`）时连 conceal 一起不设（D4）
- **代码块的 `in_code` 状态跨轮次残留**：`EndTurn()` 里复位（轮次结束 / 会话切换）；跨流式块**有意保留**（D6）——打断后的闭合围栏要靠它识别
- **跨块保留的代价**：围栏没闭合、轮次也没结束时，之后的回答行（哪怕 agent 已经换了话题）都会带前缀。这是 agent 没闭合围栏的后果，与 markdown 渲染器的行为一致——接受
- **噪音层「更暗」在浅色主题下可能看不清**：用 Vim 语义组而不是自定义灰——colorscheme 的作者已经为它选了「暗但可读」的色
- **分隔线让 buffer 变长**：每轮 +1 行。可接受
- **D5 / D6 真机零样本**：计划与围栏代码块都没在真实桥上观察到。实现只能以规范 + mock 为准，发版说明要如实写「未在真实 agent 上验证」
- **取消路径的真机样本**：`stopReason=cancelled` 在 mock 上有、真实桥上的取消流量只有一次运行覆盖到——「取消的轮次同样分隔」实现后要在 claude 上补一次真机确认
- **「着色不改文本」从此有一个例外**：围栏代码段的 `│ ` 会进 buffer。若日后有人复制聊天 buffer 的内容，代码行会带前缀——接受（用户明确要缩进与底色）
- **`UI` 归层的争议**：见 D2——实现后看真实观感再定
- **两项防御性代码在真实流程里不可观测**（突变验证实测，tasks 5.2 的 ⑦ / ⑩）：`ClearOwnSyntax`——region 已存在时再 `syntax match` 同名不产生第二个定义；`Separator()` 内的 `EndStream()`——紧跟的 `BusyClear()` 也会收流式块。两处都保留（各自保证一条顺序 / 一类重载形态），不为它们伪造能红的断言
