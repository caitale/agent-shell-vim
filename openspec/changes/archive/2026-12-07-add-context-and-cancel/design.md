# Design: add-context-and-cancel

## Context

对拍 agentic.nvim 后立项的三缺口。实现前做了两项实证（2026-12-07）：

**桥能力面（initialize 响应实测）**：

| 桥 | 版本 | promptCapabilities | sessionCapabilities | steering |
|---|---|---|---|---|
| claude-agent-acp | 0.110.1 | `{image:true, embeddedContext:true}` | close/delete/fork/options/status/title/resume… | supported |
| pi-acp（geohar） | 0.4.0 | **不声明** | 不声明 | -32601（排队语义） |

→ embeddedContext 是 claude 桥能力，pi 不保证；`session/cancel` 两桥都未显式声明（协议标准方法，按 MUST 语义假定支持，运行时降级兜底）。

**协议规范（agentclientprotocol.com/protocol/prompt-turn）**：

- `session/cancel` 是 **notification**（无 id 无响应）：`{method:'session/cancel', params:{sessionId}}`。取消完成的唯一信号是原 prompt 请求回 `stopReason:"cancelled"`
- 规范：Client 发 cancel 后 **MUST** 以 `cancelled` outcome 回复所有挂起的 `session/request_permission`；**SHOULD** 把未完成的 tool calls 标记 `cancelled`
- Agent **MAY** 在 cancel 后仍发 session/update（须在响应前发完）——客户端必须容忍尾部更新
- StopReason 五值：end_turn / max_tokens / max_turn_requests / refusal / **cancelled**
- resource 块形状：`{type:'resource', resource:{uri, mimeType, text}}`

## Goals / Non-Goals

**Goals**：轮次可取消（含权限挂起交互、尾部更新容忍、steering 交叉）；三入口上下文注入 + 双模式携带（embed/text）；待发上下文可视化与管理。

**Non-Goals**：诊断采集绑定特定 LSP 插件（首版只走 quickfix 通用路径）；上下文资源去重/缓存（每次注入即快照）；agentic.nvim 式独立 files/code 面板（用聊天 buffer 内 `[CTX]` 区替代）；`session/close`/`fork`/`title` 等新发现的能力面（另立项）。

## Decisions

### D1：cancel 是 fire-and-forget，状态收尾挂在 stopReason 上

```
Cancel():
  if cancelling → 提示「取消请求已在进行中」return        # 防重复（超时后允许重发，见下）
  if !busy → 提示「没有进行中的轮次」return
  # 发送失败不触发队列副作用（评审 B3）：不用 SendRaw——
  # SendRaw 失败尾部会 BusyClear()→ScheduleDequeue() 出队，cancel 失败反而出队
  if !protocol.Send(cancel_msg)
    render.Log('ERR', '取消请求发送失败：agent 连接已断')
    return                                                # busy 交给连接断开的既有路径处理
  cancelling = true
  # 挂起权限：规范 MUST——以 cancelled outcome 答复
  if perm_id_pending != 0
    SendRaw({id: perm_id_pending, result:{outcome:{outcome:'cancelled'}}})
    perm_id_pending = 0
    render.Log('PERM', '权限请求随取消一并撤销')
  render.Log('ACP', '已请求取消，等待 agent 停止…')
  cancel_timer = timer_start(CANCEL_TIMEOUT_MS, CancelTimeout)
```

- **不清 busy**：busy 清除仍由 stopReason 到达触发（`BusyClear()`）——cancel 发出后到 agent 停止之间轮次仍在进行，提前清 busy 会让队列误出队
- **发送失败不走 SendRaw**（评审 B3）：`SendRaw` 的失败尾部是 `BusyClear()` + `ScheduleDequeue()`——为 prompt 请求设计，用在 cancel 上会让"取消失败"变成"队列出队"。Cancel 直接判 `protocol.Send()` 返回值（`protocol.vim:61-67` 已导出，复审确认），失败只提示。**`protocol.Send()` 须 try/catch 包裹**（复审提示）：它只识别「job 已被 Stop 置空」返回 false；桥已死但句柄未清时 `ch_sendraw` 会**抛异常**——不包会让 Cancel 自身报错
- `cancelling` 标志位的作用：①stopReason 到达时区分呈现（`轮次已取消` vs `轮次结束`）②**防重复 cancel**（进行中只发一次）③steering 交叉判定（见 D3）
- **标志清理收口进 `BusyClear()`**（复审 W1：四处散写漏了第五处——`HandleResponse` 的 **error 分支**也走 BusyClear，轮次已结束但标志不清，下一轮误呈现）：`cancelling` 与 `cancel_timer` 的清理**只在 `BusyClear()` 一处**做——它是所有轮次出口（stopReason / error / Stop / SendRaw 失败）的必经点，天然全覆盖。另在 `FirePrompt()`（新轮次起点）加一道防御性清理。不再在 stopReason 分支 / Stop / ResetSessionState 散写
  - **读标志时机**：stopReason 分支先读 `cancelling` 决定呈现文案，**再**调 `BusyClear()`（顺序反了标志被清、文案永远是「轮次结束」）
- **尾部更新容忍**：规范允许 agent 在响应前继续发 update——现有 `HandleUpdate` 无需改（照常渲染），`StreamChunk` 的流式块在 stopReason 时由既有 `EndStream()` 收尾
- **超时兜底**：agent 不响应 cancel（桥不支持或卡死）时轮次永挂——timer（默认 8s，`g:agent_shell_cancel_timeout`）到时若仍 `cancelling`：提示「agent 未响应取消——可重试 :AgentCancel 或 :AgentStop 强制停止」，并**清 `cancelling` 标志**（允许用户重发 cancel，评审 W1）；**不自动 Stop**（强制杀进程是用户决策，M3 会话状态会丢）。timer 由 `BusyClear()` 统一停

### D2：权限挂起态的取消——outcome 用 `cancelled` 而非 `reject`

规范原文 MUST：`cancelled` outcome。与 M1 的 `y/n`（`selected` + allow_once/reject_once）不同形状：

```
{id, result:{outcome:{outcome:'cancelled'}}}   # 规范要求的取消答复
{id, result:{outcome:{outcome:'selected', optionId:'reject_once'}}}   # 用户拒绝（既有）
```

**mock 夹具须加 `cancelled` 分支**（评审 B2）：现 mock 的 `on_client_response` 把非 approved 一律回 `refusal`——`cancelled` outcome 会被误判成拒绝，spec「权限挂起态取消」场景的 stopReason 锚就错了。mock 改两处：①`on_client_response` 判 `outcome=='cancelled'` → 挂起轮以 `stopReason:'cancelled'` 收尾，**且不发「权限被拒绝」文案 chunk**（取消不是拒绝，复审提示），与 `refusal` 分支并列互斥；②`session/cancel` 处理器对挂起态轮次：置 `self.pending = None` 并立即以 `cancelled` 响应原 prompt_id——**先到者生效，后到的 perm 答复因 `pending` 已空被忽略**。两种到达顺序均覆盖（复审确认）：perm 答复先到 → 走既有 refusal 分支（用户先拒绝再取消，拒绝是真实结果）；cancel 先到 → perm 答复被忽略

### D3：与 steering 的交叉

busy 中 cancel 后，在途的 `_session/steering` 请求可能晚于 cancel 到达响应：

| 到达顺序 | 处理 |
|---|---|
| steer 响应先到（injected）→ 再 cancel | 正常：steer 已注入的内容随轮次一起被取消 |
| cancel 先发 → steer 响应后到 | 响应照常处理（outcome 呈现不变），但 `cancelling==true` 时不触发任何轮次状态变更（本来也不触发——steer 响应不改 busy） |
| cancel 后 steer 响应是**错误** | 走既有 `HandleSteerError`；`cancelling==true` 时**不计入** `steer_probe_fails` 探测收敛计数（轮次被取消导致的错误不是能力信号，防假降级） |

### D4：上下文注入——统一进 pending 列表，单一组包函数按模式展开

```
context.vim（新模块，纯数据采集，不依赖 session——避免环形 import 加重）:
  CollectFile(path)   → {kind:'file', uri:'file://<abs>', mime, text, label:'README.md'}
  CollectSelection()  → {kind:'selection', uri:'file://<abs>#L10-25', mime, text, label:'main.py:10-25'}
  CollectDiagnostic(scope) → {kind:'diag', uri:'vim://diagnostics/<buf>', mime:'text/plain', text:<格式化>, label:'诊断 ×3'}
  （均返回 dict；失败返回 {}，调用方提示原因）

session.vim:
  var pending_ctx: list<dict<any>>     # 待发上下文（图片槽 pending_image 保持不动——M4 既有契约）
  AddContext(item) → add(pending_ctx, item) + render.ContextChanged()

  # 单一组包入口（评审 B1：原 SendPromptText/SteerText 是两段复制粘贴且已分叉）
  BuildBlocks(text: string): list<dict<any>>
    blocks = text != '' ? [{type:'text', text}] : []
    if !empty(pending_image) → add(blocks, image块)
    for c in pending_ctx
      embed 模式 → add(blocks, {type:'resource', resource:{uri, mimeType, text}})
      text  模式 → add(blocks, {type:'text', text:'<attached:' .. label .. '>\n' .. text .. '\n</attached>'})
    return blocks
  CommitAttachments()   # 清槽——只在「确认提交」后调用
    pending_image = {} ; pending_ctx = [] ; render.ContextChanged()
```

- **清槽延后到确认提交**（评审 B1）：原 `SteerText` 在能力判定**之前**清 `pending_image`——`none` 拒绝时图已静默丢失（M5-a 遗留 bug，本 change 一并修）。新流程：`BuildBlocks` 只读槽组包；`CommitAttachments` 的调用点**收口到两个"真正发出"的函数**：

  | 发出函数 | Commit 时机 | 说明 |
  |---|---|---|
  | `FirePrompt(blocks)` | 发送成功后 | 普通发送 + 队列出队 + steer queued 降级的共同出口——**唯一 Commit 点**（SteerQueued 自身不 Commit，避免双清） |
  | `FireSteer(blocks)` | 发送成功后 | native steering 直发 |
  | **首探（unknown 态）** | **不在发出时 Commit** | 见下 |

- **首探路径的 Commit 时机 = 探测结果确认后**（复审 FAIL 项）：unknown 态首探 `_session/steering` 是"不知道能不能发"的试探——发出时 Commit 的话，探测失败附件就凭空丢了。正确流程：
  ```
  SteerText() unknown 分支：
    blocks = BuildBlocks(text)          # 只读
    steer_last_blocks = copy(blocks)    # 快照供降级重发
    SendRaw(首探请求 with blocks)       # 不 Commit
  HandleSteerResult():                  # 探测成功（injected/startedNewTurn）
    CommitAttachments()                 # ← 这里才 Commit
  HandleSteerError() -32601 降级:
    SteerQueued(steer_last_blocks) → FirePrompt → Commit   # 快照重发，单次 Commit
  HandleSteerError() 其他错误（非 -32601）:
    steer_last_blocks = []              # 清快照；槽未动——附件保留（spec「被拒绝的请求不清空」）
  ```
- **`Enqueue` 改返回 bool**（复审 W3）：队列满时拒绝入队——此时 prompt **未提交**，附件必须保留。`SendPromptText` 只在 `Enqueue()` 返回 true 后 Commit；满队提示里追加「附件已保留」
- **首探窗口内的新注入**（实现期发现，已知边界）：首探请求在途的几十毫秒内若用户又注入了新附件，首探成功时的 Commit 会把它们一并清掉（它们不在首探快照里，没被发送）。窗口极窄（需要用户在一次按键的往返间隔内完成另一次注入），精确修复需把附件标识带进快照——复杂度不匹配，**接受为已知边界**；用户可重新注入。`was_probe` 守卫已把 Commit 严格限定在首探路径，不影响 native 态
- **模式判定**：`preset.context_mode` 显式声明优先；否则握手响应 `agentCapabilities.promptCapabilities.embeddedContext == true` → embed，**否则默认 text**（pi 实测不声明——保守默认保证 universally 兼容）。注意能力声明嵌套在 `agentCapabilities` 内（两桥样本实证），不是顶层
- **text 模式的包裹标记**：用 `<attached:label>` 标签让 agent 能区分多个附件边界；不用 XML 转义（代码原文原样，agent 需要真实内容）
- **文件大小上限**：文本资源上限 256KB（`g:agent_shell_context_max_bytes`），超限截断并标注 `…（已截断，原 N bytes）`

### D5：注入后不自动发送；「提交」即清槽（含入队）

与 agentic.nvim 的 `add_selection` 行为对齐（加入上下文，等用户写 prompt 一起发）。注入只做：加入列表 + 渲染 `[CTX]` 行 + **不发送**。

理由：注入的内容几乎没有独立成 prompt 的语义（"这是报错"——然后呢？），用户几乎总要补一句话。立即发送会产生无指令的空转轮次，浪费 token。

**「发送」的精确定义 = 提交成功**（评审 W3 + 复审）：prompt **成功**进入 `Enqueue(blocks)` 时 blocks 快照已含附件块——busy 入队同样算提交，入队即清槽（否则出队重发时重复携带）。**队列满被拒不算提交**：附件保留在待发区，用户 `:AgentQueueClear` 腾位后重发。`[CTX]` 待发区在成功入队后即空；排队日志补「含附件 N 项」供追溯。

**空输入放行扩展**（评审 W2）：`SendInput` / `SteerInput` 的空输入判定从「仅图片」扩为「图片或上下文」——用户只注入附件不打字按 `<CR>` 可发送（text 模式下 blocks 非空；embed 模式下纯 resource 块 prompt 是合法的 prompt）。UI 提示语义与 M4 图片-only 发送一致。

### D6：待发区渲染——聊天 buffer 内联，不做独立面板

```
[CTX] 待发上下文 2 项：
[CTX]   1. README.md (12.3KB)
[CTX]   2. main.py:10-25 (selection)
```

- 每次列表变化**重绘**：删旧行插新行——行号锚存 `ctx_block_lnum`，与 `tool_blocks` 同款模式。**锚漂移**（评审 N1）：新日志插在分隔线上方即 CTX 块之下，块不下移——但**上方**的历史增长不影响它；只有 CTX 块自身之上的删除才会漂（本 change 无此操作）。每次 `ContextChanged` 重绘前用 `Reanchor` 同款思路按标题文本重定位更稳：重绘时先 `searchpos`/全 buffer 扫标题行 `^\[CTX\] 待发上下文`，找到则原地替换，找不到则新插
- 列表为空时整块移除（不渲染空标题）
- **删除入口**：`:AgentContextRemove N`（按序号）——首版不做 buffer 内 `d` 键（历史区受 `[` 发送防线保护，光标导航删除易误触；命令式更符合 Vim 脚本化习惯，且与 `:AgentQueueClear` 既有风格一致）

### D7：诊断采集——quickfix 通用路径

```
CollectDiagnostic(scope, buf):   # scope: 'line' | 'buffer'；buf 显式传入
  qf = getqflist()
  过滤：item.valid == 1 && item.bufnr == buf && item.lnum > 0
        （line 模式再过滤 item.lnum == 目标行）
  格式：`<path>:<lnum>: <type>: <text>` 每行一条
  无结果 → {} + 提示「当前无诊断」
```

- **「当前 buffer」必须由命令层捕获后显式传入**（评审 W5）：从聊天窗执行时 `bufnr('%')` 是聊天 buffer，过滤恒空。plugin 层的命令定义用 `<cmd>` 形态或 `-range` 确保在原窗口上下文求值（见 D8）
- 不绑 ALE/vim-lsp/CoC——各插件都 populate quickfix，通用路径覆盖面最广。诊断在 loclist（`getloclist`）时首版不覆盖——README 说明；后续按反馈加 loclist 回退

### D8：注入命令的窗口上下文——`<cmd>` 形态

三个注入命令都依赖**调用时的编辑窗口**（当前 buffer / visual 标记 / 光标行），用 `:<cmd>` 映射形态而非 `:call` 形态——`<cmd>` 不触发 `cmdwin` 也不切换窗口上下文，`'%`、`'<`、`line('.')` 都在原窗口求值：

```vim
command! -bar AgentAddFile call agent_shell#context#AddFile(<q-args>)      " 命令行直接敲：当前窗口即编辑窗
xnoremap <silent> <leader>as :<c-u>call agent_shell#context#AddSelection()<cr>
nnoremap <silent> <leader>ad :call agent_shell#context#AddDiagnostic('line')<cr>
```

- **选区标记**（评审 W4）：命令执行时 visual 已退出但 `'<`/`'>` 仍在——**但它们是 buffer-local**，在聊天窗执行返回 `[0,0,0,0]`。`AddSelection` 读标记后校验非 0，为 0 提示「没有选区记录」；字符选区 `'>` 的 col 可能是 2147483647（`v:e`），用 `col('$')` 截断到行尾
- 推荐映射写进 README（插件不强制绑键，保持现有「命令为主、映射由用户配」的风格）

### D9：mock 慢轮次夹具——daemon 线程推 chunk

现状：mock 的 `run_turn` 在 stdin 读循环里**同步跑完**（`mock_agent.py:131-216`），没有任何「长时间挂起」的轮次——cancel 测试没有可中断的目标（评审 W6）。

```
MOCK_SLOW_TURN=N（环境变量）:
  run_turn 开头若设置（与权限流互斥，不走权限分支）：
    self.slow_prompt_id = prompt_id      # ← cancel 处理器需要它来响应
    self.cancelled = False               # 每轮复位（否则第二轮立即被取消）
    起 daemon 线程：
      for i in range(1, N+1):
        time.sleep(1)
        if self.cancelled: return
        with self.out_lock: self.chunk("agent_message_chunk", {"text": f"tick {i}\n"})
      # 正常数完——单次响应保证：先清 id 再 respond
      with self.out_lock:
        if self.slow_prompt_id is not None:
          pid, self.slow_prompt_id = self.slow_prompt_id, None
          respond(pid, {"stopReason": "end_turn"})
  主线程立即返回 stdin 循环——可继续收 session/cancel

  session/cancel 处理器：
    self.cancelled = True                # 线程看到后退出（互斥于 tick 发送）
    if self.pending:                     # 权限挂起态（既有路径，D2）
      pid, self.pending = self.pending["prompt_id"], None
      respond(pid, {"stopReason": "cancelled"})
    elif self.slow_prompt_id is not None:  # 慢轮次
      with self.out_lock:                # 与线程的「正常数完」响应互斥——只响应一次
        pid, self.slow_prompt_id = self.slow_prompt_id, None
        respond(pid, {"stopReason": "cancelled"})
```

- **stdout 必须加锁**（`threading.Lock`）：daemon 线程与主线程同时 `send()` 会撕裂 JSON 行；**cancel 响应与「数完」响应共用同一把锁**——保证单次响应（先清 `slow_prompt_id` 再 respond，两处对称）
- **`slow_prompt_id` 是慢轮模式的 prompt 句柄**（复审：原伪码缺它——慢轮与权限流互斥，`self.pending` 始终为 None，cancel 处理器拿不到 id）
- **`cancelled` flag 每轮复位**（复审）：实例级 flag，`run_turn` 入口重置，否则第二轮一启动就被当成已取消
- **与权限流互斥**：`MOCK_SLOW_TURN` 开启时 `run_turn` 不走权限请求分支（两条挂起路径不叠加，测试语义单一）
- **线程看不到 client 的后续响应**：cancel 路径靠 flag + 共享 id 通信，不依赖线程读 stdin
- **daemon 线程随进程退出**：Vim `AgentStop` 杀进程时线程自然消亡，无需 join

### D10：取消键位——normal 态 `<C-c>`，且让位交互 API

- 聊天窗 **normal 态**映射 `<C-c>` → `:AgentCancel`（与 opencode.nvim / agentic.nvim 生态惯例一致）
- **insert 态不映射**（那是用户中断输入的习惯键，抢占会丢输入）
- **交互 API 让位**（评审 W7）：`:AgentPick` 用 `inputlist()`——运行期间 normal 态 `<C-c>` 是用户中断选择的键。`<cmd>` 映射在命令进行中不生效（映射只在等待输入时解释），`inputlist` 抢占输入流期间 `<C-c>` 走 Vim 原生中断——**不受映射影响**。测试加一条断言：`Pick()` 进行中映射存在但中断行为不被劫持（headless 不可测交互本体，改为文档声明 + 真机验证项）

## Risks / Trade-offs

- **cancel 无响应超时**：桥不支持 cancel 时轮次永挂 → D1 timer 提示 + 用户 `:AgentStop` 兜底。不做自动 Stop（丢会话状态是更坏的结果）
- **embed 模式 pi 侧静默丢弃**：若 pi 桥收到未知 block 类型——默认 text 模式规避；用户显式声明 `context_mode:'embed'` 给不支持的桥属配置错误，错误呈现靠 agent 自己
- **上下文快照时效**：注入后用户改了文件，发送的是旧快照——可接受（与 agentic.nvim 行为一致）；`[CTX]` 行显示注入时刻的大小供参考
- **quickfix 跨 buffer 污染**：`getqflist()` 可能含其他项目文件的旧条目——严格按 bufnr 过滤；`line` 模式双重过滤
- **memory 泄漏**：pending_ctx 在会话切换时未清 → `ResetSessionState()` 一并清（与 queue/pending_image 同款边界，M4 既有模式）
