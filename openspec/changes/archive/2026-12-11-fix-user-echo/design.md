# Design: fix-user-echo

## Context

事实基础（2026-12-09/11 核对，详见 proposal）：

- 两个真实桥（claude-agent-acp v0.110.1、pi-acp v0.4.0）在所有路径上都**不推** `user_message_chunk`；mock 有三处会推
- 协议：该更新无 MUST/SHOULD 要求；`session/update` 的 params **无任何字段能关联到具体 prompt 请求**；加载会话时回放历史用户消息是合法用途
- 现状各路径回显行为：

  | 路径 | 现状 |
  |---|---|
  | 普通 prompt（`<CR>` / `:AgentSend`） | 不回显（靠 agent 推回） |
  | 入队（busy 时排队） | 不回显，只有 `[QUEUE] 排队中` |
  | steering native | 本地回显 `[你·STEER]`，只取首个 text block |
  | steering 首探 | 结果确认后回显 `[你·STEER]` |
  | steering queued 降级 | 不回显——依据「由 agent 回推」，真实流量证伪 |

## Goals / Non-Goals

**Goals**：真实 agent 下每一条自己发出的消息都可见；会推回的桥不双显；会话加载的历史回放不被吞；queued 路径补齐；`[你]` 行首次获得测试覆盖。

**Non-Goals**：把 agent 推回的加工内容（如图片占位文本）合并进本地回显；按 `messageId` 做细粒度去重（真实桥不推、mock 不带，无实测价值）；多行消息的续行前缀对齐；改 `[你·STEER]` 的标签样式。

## Decisions

### D1：回显状态用一个布尔量，语义是「当前这一轮的用户消息已在本地显示」

```
var echoed_this_turn = false   # 本轮用户消息已本地回显（agent 再推 user_message_chunk 则跳过）
```

- **为什么是一个布尔量而不是集合/队列**：协议无法把 update 关联到具体请求，任何「按 id 记账」的方案都没有可靠锚点。同一时刻至多一个轮次进行中（客户端队列保证串行），所以「本轮是否已回显」一个位就够
- **置位点 = 本地回显发生的时刻**（见 D2）；**清除点 = 轮次出口**（见 D3）

### D2：置位点跟着「真正发出」走，复用 CommitAttachments 的收口

回显必须发生在消息**确实发出去**之后，否则被拒绝的请求会留下一条没发出去的 `[你]`。这与附件清槽是同一个时机问题——add-context-and-cancel 已经把「确认提交」的收口点理清了，直接复用。

**置位点共三处**（评审 B1 澄清——此前 tasks 写「FirePrompt 是唯一置位点」与 steering 两处自相矛盾）：

| 置位点 | 回显样式 | 覆盖的发送路径 |
|---|---|---|
| `FirePrompt(blocks, echo_text, echo_kind)` | 默认 `[你]`；steer 降级时 `[你·STEER]` | 普通发送 / 队列出队 / steer queued 降级 |
| `FireSteer(blocks, text)` | `[你·STEER]` | native 直发 |
| `HandleSteerResult`（首探成功时） | `[你·STEER]` | unknown 首探 |

**steer 降级路径的样式与单次回显**（复审发现的双显风险）：`-32601` 降级与 queued 态都经 `SteerQueued → FirePrompt`。`FirePrompt` 本身只知道自己「在发一条 prompt」，不知道它源自转向——若让 `FirePrompt` 按普通消息回显 `[你]`、再让降级路径单独回显 `[你·STEER]`，就是两条。所以：

```
def FirePrompt(blocks, echo_text = '', echo_kind = '你')
  ...
  render.EchoUser(echo_kind, echo_text)     # 回显只在这一处发生，样式由调用方决定
SteerQueued(blocks, text) → FirePrompt(blocks, text, '你·STEER')
```

- 样式按**来源**定，不按**通道**定：降级的转向虽然走了普通 prompt 通道，用户按的是转向键，显示成 `[你·STEER]` 才对得上 steering spec「降级为 queued 后经普通 prompt 发出」仍属转向回显
- 既有 `steer_queued_ctx` 标记（W6：本轮 prompt 错误是否源于 steer 降级）用途不同（错误呈现），不拿来兼作回显样式——职责分开

**不回显、不置位的路径**：入队（还没发出，见下）/ `none` 拒绝 / 空输入 / 未就绪 / 队列满 / 首探失败 / **发送失败**。

**前置改动：`SendRaw` 必须返回 bool**（评审 B1）。现在它没有返回值，`FirePrompt` 无法得知发送是否成功——「发送成功后回显」在现有签名下实现不了。实测失败路径的顺序是：`SendRaw` 失败 → 内部 `BusyClear()` 清位 → 若此时再回显并置位，结果是 `[ERR]` 在前、`[你]` 在后，且 `busy=false` 下 `echoed_this_turn` 残留为 true。所以：

```
def SendRaw(msg: dict<any>): bool        # 改为返回发送结果
FirePrompt(blocks, echo_text = '', echo_kind = '你'):
  ClearCancelling(); busy = true; NotifyBusyChanged()
  if !SendRaw(prompt 请求)              # 发送失败：SendRaw 内已 [ERR] + BusyClear
    return                              # 不回显、不置位、不 Commit
  endif
  render.EchoUser(echo_kind, echo_text) # 先回显（见下方的顺序约束）
  echoed_this_turn = echo_text !=# ''   # 仅附件无文字 → 不置位（D6b）
  CommitAttachments()
```

- **发送失败时附件槽保留是对的**：消息没发出去，`CommitAttachments` 不执行，待发区的附件原地不动——与既有 spec「未成功提交不清空」（prod-features）一致，用户修好连接后可以直接重发

- **入队不回显**：入队的消息还没发出，此刻回显会让聊天记录显示一条 agent 尚未收到的消息，且与 `[QUEUE] 排队中` 日志重复表达同一件事。出队时 `FirePrompt` 回显——用户看到的是「排队中 → （前一轮结束）→ `[你] 消息` → 回答」，与实际发送顺序一致
- **回显必须在 `CommitAttachments` 之前**（评审 W7）：`CommitAttachments` 会触发 `render.ContextChanged()`，后者原地删除 `[CTX]` 待发区并调整 `input_lnum`。实测「回显 → Commit」的顺序下行号锚正确（`[你]` 紧随其后、待发区已清）；调换成「Commit → 回显」需重新验证锚点，不要调换

### D3：清除点——`BusyClear()` 与 `ResetSessionState()` 两处

```
BusyClear()            末尾：echoed_this_turn = false
ResetSessionState()    开头：echoed_this_turn = false
```

- **`BusyClear`** 覆盖有轮次收尾的出口：stopReason / error / `SendRaw` 失败
- **`ResetSessionState`** 覆盖会话边界与 `Stop()`。**`Stop()` 路径依赖这里**（评审 B2）：`Stop()` 走的是 `busy = false` 直接赋值，**不经 `BusyClear`**；它能清掉回显位，是因为在置 `busy = false` **之前**先调了 `ResetSessionState()`（现顺序：`ResetSessionState()` → `sessions.ClearListEntries()` → `if busy … = false`）。**这个先后顺序是本设计的依赖**——若日后把 `ResetSessionState()` 挪到 busy 分支之后，残留位会在 `Stop` 后存活，并在下一次 `busy` 变真时吞掉那一轮的推回。在 `Stop()` 的 busy 分支加注释钉住这个依赖
- **为什么两处都要**：不清的话下一轮 agent 推回的用户消息会被误吞。真实桥不推所以察觉不到，但会推的桥（mock）下一轮就丢回显
- **`ResetSessionState` 独立存在的理由**：会话切换（`session/new` 响应 / `HandleLoadResult`）不经过 `BusyClear`，而新会话的历史回放不该被上一个会话的回显状态吞掉

**置位在 idle 下是「预备位」**（评审 W5）：首探在空闲时进行，置位后 `busy == false`，`IsTurnEchoed()` 仍为 false——窗口**随后续 `busy` 变真才开启**（如首探结果是 `startedNewTurn`，桥自起轮次）。若结果是 `injected` 而没有轮次跟进，该位保持为真但窗口不开（`busy` 为假），无害；它会被下一次 `BusyClear` / `ResetSessionState` 清掉。这个语义是刻意的：窗口的开关只由 `busy` 决定，回显位只决定「开了之后吞不吞」。

**`startedNewTurn` 是没有 stopReason 保证的轮次出口**（评审 B2，已知边界）：桥自起的轮次没有对应的客户端 prompt 请求，客户端无法确认它何时结束；实测该状态会保持到用户 `Stop()`（届时 `ResetSessionState` 清位）。期间若有 `user_message_chunk` 推回会被吞——对真实两桥无影响（不推）；会推的桥上，自起轮次内的用户消息回显会缺失。记入 Risks。

### D4：`render.Update` 的去重判定——只在「轮次进行中且本轮已回显」时跳过

```
user_message_chunk 分支：
  if session.IsTurnEchoed()   # busy && echoed_this_turn
    return                     # 本地已显示，agent 的推回不重复
  EndStream() / Log('你', text)   # 照旧
```

- **窗口 = busy && echoed_this_turn**。两个条件都要：
  - 只看 `echoed_this_turn`：轮次结束后才到达的迟到 chunk 会被吞
  - 只看 `busy`：会吞掉「轮次进行中但本轮还没回显」的合法推送（例如 agent 在客户端回显之前就推回的竞态）
- **stopReason 之后到达的推回是确定行为，不是「不会发生」**（评审 W1）：stopReason 分支的顺序是**先 `render.Log` 收尾行、再 `BusyClear()` 清位**。同一 stdin 流内消息顺序有保证，所以：
  - chunk 在 stopReason **之前**到达 → 窗口仍开 → 被吞（正确）
  - chunk 在 stopReason **之后**到达 → 位已清 → **照常显示，位置在「轮次结束」行之下**
  - 后者对真实两桥不会发生（不推）；对会推的桥，若它在收尾之后才推用户消息，聊天里会出现「回答在前、`[你]` 在后」。这是接受的边界，不额外处理
- **会话加载不受影响的证明**：`session/load` 响应处理（`HandleLoadResult`）调 `ResetSessionState()` 清位；此刻不在轮次中（`busy == false`）。桥随后的历史回放 `user_message_chunk` 满足「busy 为假」→ 照常显示
- **判定量由 session 持有，render 只查询**：render↔session 已有环形 import（实测可行），沿用 `render` 调 `session.IsBusy()` 的既有模式，新增 `IsTurnEchoed()`
- **另导出一个不带 `busy` 的只读查询 `TurnEchoPending(): bool`**（复审 W2 后续：`dedupe_after_stop_cleared` 是假断言）。原因：`IsTurnEchoed()` 返回 `busy && echoed_this_turn`，而 `Stop()` 后 `busy` 本来就是 false——用它断言「Stop 清了位」恒为真，测不到位本身。靠后续行为也测不出：重新握手时 `session/new` 响应会再调一次 `ResetSessionState()` 兜底清位，把 Stop 那一次清位是否生效掩盖掉。所以必须直接观察位。这个导出的语义独立成立（「用户消息已回显、等待轮次收尾」），不是测试后门；测试里与 `IsBusy()` 配合断言：Stop 后 `IsBusy() == false` **且** `TurnEchoPending() == false`

### D5：回显函数——普通消息与转向消息共用一个多行写入器

```
render.EchoUser(kind: string, text: string)   # kind: '你' | '你·STEER'
  if text ==# ''            # 显式判空：split("", "\n", true) 得 [''] 不是 []
    return
  endif
  EndStream()
  did_mark_thought = false
  var body = trim(text, "\r\n", 2)   # 去末尾换行；不去首尾空格
  for raw in split(body, "\n", true)
    var line = substitute(raw, "\r", "", "g")   # 先算进变量——别嵌在 $'' 插值里
    LogLines(['[' .. kind .. '] ' .. line])       # 用 .. 拼接，不用 $'…{…}'（插值坑速查）
  endfor
```

- **多行消息**：`Log()` 把整段文本塞进一行（`[你] 第一行\n第二行` 的 `\n` 留在行内）。用户在输入区写的多行消息要按行显示，否则续行看不到前缀、分不清边界
- **实测三个必须处理的细节**（legacy 与 vim9 双语境探针结果一致）：
  - **空文本 split 得 `['']`**，不是空列表——不显式判空会写出一条空的 `[你]` 行
  - **末尾换行多出一个空元素**：`split("x\n", "\n", true)` 得 `['x', '']`——输入区文本常以换行结尾，不 trim 会多一条空续行
  - **CRLF 的 `\r` 留在行内**（显示成 `^M`）：粘贴内容可能带 `\r`，逐行剥掉
- **先 `EndStream()`**：与 `Update()` 里 `user_message_chunk` 分支一致——用户消息插在 agent 流式输出中间时，先收尾流式块，避免回显被拼进上一段回答的尾部
- **`EchoSteerText` 改为调它**：消除两份回显逻辑；同时修正「只取首个 text block」（见 D6）
- **`Update()` 里 agent 推回的分支也走它**：两处共用同一个写入器，保证本地回显与推回显示的形态完全一致（去重后用户看不出区别）

### D6：回显的文本取什么——用户原文，不是组包后的 blocks

回显内容取**用户输入的原文**（`SendPromptText(text)` / `SteerText(text)` 的入参），不从 `blocks` 里反解：

- text 模式下上下文附件会被拼成 `<attached:标签>…` 文本块，与用户文字混在同一个 blocks 数组里。从 blocks 取会把附件正文（可能几十 KB）当成用户消息显示出来
- 附件的呈现已有专门日志（`[CTX] 上下文已携带 N 项` / `[IMG] 附件已发送`），回显不重复
- **原文怎么传到位**（评审 B3：`SteerQueued → FirePrompt` 链上原文曾无来源）：
  - 普通路径：`SendPromptText(text)` 把 `text` 传给 `FirePrompt`；`FirePrompt` 新增可选参数 `echo_text = ''`
  - 入队路径：`queue` 条目新增 `text` 字段保存原文；`DequeueFire` 取出传给 `FirePrompt`
  - **steering 路径——`steer_last_text` 的四个读写点**：
    | 位置 | 操作 |
    |---|---|
    | `SteerText`（unknown 首探发出时） | 写：`steer_last_text = text` |
    | `HandleSteerResult`（首探成功） | 读并清：回显后 `steer_last_text = ''` |
    | `HandleSteerError` 的 -32601 降级 | **读并清**：原文传给 `SteerQueued(blocks, text)`，再由它传给 `FirePrompt` |
    | `HandleSteerError` 的其他错误 | 清：`steer_last_text = ''`（消息没发出，不回显） |
  - `SteerQueued` 的两个调用点都要传原文：`SteerText`（queued 态，手里有 `text`）与 -32601 降级（从 `steer_last_text` 取）
  - native 态（`FireSteer`）不经过 `steer_last_text`——它发出即成功，直接用 `text`

### D6b：仅附件无文字的语义（评审 W4）

`text == ''` 时不回显 `[你]` 也**不置位**（没有用户文字可显示；附件日志已足够）。后果需要明确：

- 真实桥（不推）下，仅附件的消息**没有任何 `[你]` 行**——聊天里只看到 `[CTX] 上下文已携带` / `[IMG] 附件已发送` 日志和 AI 的回答
- 会推回的桥（mock）下，因为没置位、窗口不开，agent 推回的内容**照常显示**——mock 对图片 block 推的占位文本 `[image: image/png 12 chars]` 会显示成 `[你] [image: …]`。这是合理的：那是 agent 告知的「我收到了一张图」，不是重复
- spec 相应写成「不出现内容为空的 `[你]` 行」，而不是「不出现任何 `[你]` 行」
- **同一轮内 agent 推多条 update**（复审确认的一致性）：置位只发生在三个置位点，`Update()` 分支调 `EchoUser` 显示推回内容时**不置位**。所以仅附件的那一轮里，agent 若先推图片占位、再推别的 `user_message_chunk`，两条都显示——与 D6b「没置位、窗口不开、推回照常显示」一致。带文字的那一轮则相反：置位后该轮所有推回都被吞，不论几条
- **「看似空的输入」边界**：输入区只有空白（如单独一个换行、几个空格）时，`SendInput` 判定为非空会发出，回显产出一条 `[你] `（前缀后为空）或 `[你]   `。这与「仅附件无文字」不同——用户确实按了发送、内容确实发出去了，回显如实反映。spec 的「内容为空的回显行」只约束 `text ==# ''` 的情形（D5 显式判空），不约束纯空白输入。实测 `"\n"` → 1 行 `[你] `，`"  \n"` → 1 行 `[你]   `（trim 只去末尾换行，不去空格）

### D7：mock 的两种桥形态都要可测

```
MOCK_NO_USER_ECHO=1   # 模拟真实桥：文本回显与排队轮回显两处不推
（未设置）             # 现状：会推——去重逻辑的测试对象
```

- **不把 mock 改成「与真实桥一致、永不推」**：那样去重逻辑就没有夹具可测，回到「真实桥不推所以没发现问题」的老路
- **保留推送 + 加开关**：默认形态钉住去重（不双显），开关形态钉住回显（真实桥下每轮有 `[你]`）。两种形态都是回归面
- **开关只管两处有真实证据的推送**（评审 W6）：`run_turn` 的文本回显、`drain_server_queue` 的排队轮回显——真实样本证明两桥在这两种情况下都不推
- **图片占位那条推送（`run_turn` 里 `[image: …]`）不受开关控制，保持原样**。理由：现有真实样本里的 prompt **全是纯 text**，没有任何带 image/resource 的请求——真实桥对图片 block 推不推 `user_message_chunk` **没有证据**。没有证据的地方不假装模拟真实，保持现状并在此声明这是未实证项。按 D6b，仅图片无文字时客户端不置位，这条推送本来就会照常显示，不受去重影响

### D8：连带更正——测试与 spec 里的错误事实

- **两条既有断言需反转，不是一条**（评审 B4）：
  1. `t/test_steer_modes.vim` 的 `s:chat !~# '\[你·STEER\] steer-queued-msg'`——把「queued 不回显」当正确行为保护。反转，原处注明：依据（pi 会回推）被 `t/replay/pi-queued.jsonl` 的真实流量证伪
  2. `t/test_protocol_session.vim` 的 `sendinput_multiline_ordered`——断言 `[你] line one` 与 `line three` 在**同一行**，注释写「mock 将整条 prompt 回显为单行」。它保护的是现状：多行消息被挤成一行、换行以字面 `\n` 留在行内。按 D5 按行拆分后必然翻红。反转：**三条** `[你]` 行依次相邻（`line one` / 空行保留为 `[你] ` / `line three`），`line one` 与 `line three` 不在同一行
- steering spec「转向消息本地回显」场景的括号说明是错误事实的来源，用 MODIFIED 整条替换
- **`acp-session` spec 也有一条冲突**（评审 B4）：既有场景写「收到 user_message_chunk … 各自在聊天 buffer 呈现」，与本 change 的「已本地回显的轮内不重复呈现」直接矛盾。需补 `acp-session` 的 MODIFIED delta，把该场景限定为「未被本地回显覆盖的 user_message_chunk」。proposal 的 Capabilities 同步补上

## Risks / Trade-offs

- **服务端排队的消息会双显（已知边界，接受）**（复审点名，逐帧推演确认）：会推回**且会排队**的桥上，busy 时发的消息时间线是这样的——
  1. 客户端 `FirePrompt` 发出 → 本地回显 `[你·STEER] msg` → 置位
  2. agent 把消息**排进服务端队列**（前一轮还在跑），此刻不推 `user_message_chunk`
  3. 前一轮结束 → 客户端 `BusyClear()` → **清位**
  4. agent 执行排队消息 → 推 `user_message_chunk` → 位已清 → **照常显示 `[你] msg`**

  同一条消息显示两次（一次本地回显、一次推回）。根因：客户端以为「发出即开始一个新轮次」，而 agent 是「排队、等前一轮结束再执行」——**两边的轮次边界对不上**，而协议没有任何字段告诉客户端这条消息是被排队了还是立即处理了（pi 的排队提示在不可靠的 `_meta` 里）。D3 的「轮次结束清位」和「排队消息的推回来得晚」天然冲突。

  **为什么不修**：可行的修法是「位不随 BusyClear 清，被一次推回用掉才清」——但那会把轮次结束后到达的**历史回放**也吞掉（D4 刚为它开了窗口），代价更大；按条数记账又回到「无法关联请求」的老问题。

  **为什么可以接受**：触发需要桥**同时**满足「推 `user_message_chunk`」和「服务端排队」——真实两桥都不推（`pi-queued.jsonl` 正是排队场景的样本，0 行）。只有 mock 的 `MOCK_STEER=queued` 形态会触发。**用一条测试把这个已知行为钉住**，并注明这是接受的边界——否则以后有人看到双显会以为是回归
- **迟到 chunk 的归属**：轮次结束后才到达的 `user_message_chunk` 因状态已清会照常显示。若某桥在 stopReason 之后才推用户消息，会出现「回答在前、`[你]` 在后」。真实两桥不推，不会触发；记为已知边界
- **同一轮内多条消息的推回无法区分**（评审 W3，固有限制）：轮次进行中先发普通 prompt、再发 steering（native）后，窗口是开着的。此时 agent 推回的 `user_message_chunk` 不论对应哪一条，都会被吞——`session/update` 没有字段能关联到具体请求。**这在实际中不造成丢失**：两条消息都已各自本地回显过（普通 prompt 在 `FirePrompt`、steering 在 `FireSteer`），吞掉的只是重复。唯一的例外是「某条消息发出后没被回显」——而回显是在发送成功的同一个调用栈里同步完成的，早于 agent 的任何响应，所以不存在「消息已发出、尚未回显、推回已到」的窗口
- **`startedNewTurn` 自起轮次内的回显缺失**：见 D3 末尾。会推的桥上，桥自起轮次内推回的用户消息会被吞；靠用户 `Stop()` 清位。真实两桥不推，无影响
- **agent 加工后的内容丢失**：桥推回的可能是加工版。本地回显用户原文后，文本部分的加工版被去重吞掉。图片占位不受影响（D6b/D7：仅图片时不置位，占位照常显示）
- **多行续行的前缀**：D5 定为**每行都带 `[kind]` 前缀**（不是只有首行带）。原因：聊天 buffer 是按行 append 的扁平文本，裸续行无法与上一条消息的裸续行区分。每行带前缀最不容易看错归属。若觉得续行前缀冗余，属后续视觉打磨
- **`SendRaw` 签名变更**：改为返回 bool 后，所有忽略返回值的既有调用点仍然合法（vim9 允许丢弃返回值）；但 `Cancel()` 那条路径本来就是刻意绕开 `SendRaw` 直发（其失败尾部的 BusyClear 有队列副作用），不要顺手把它改回 `SendRaw`
- **`FirePrompt` 签名变更**：新增可选参数，既有 `FirePrompt(blocks)` 调用形态仍合法（评审 N1 实测确认）；本 change 仍需逐一补上原文参数
- **回显早于 agent 实际处理**：本地回显在发送后立即出现，agent 可能稍后才处理（排队、网络）。用户看到「已发出」而非「已处理」——与聊天应用的通行语义一致
