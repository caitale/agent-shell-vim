vim9script
# session.vim — ACP 会话状态机：握手序列、轮次、权限挂起、会话生命周期（M3）
#
# 分发权归属：protocol 的行回调转发到这里；本模块解析后调 render 呈现。
# wire format（对拍真实适配器实证，勿改）：
#   - session/update 判别字段：params.update.sessionUpdate
#   - session/new|load params 必带 mcpServers: []（zod 校验，缺失即 -32602）
# M3 id 分派（add-session-management design D7，评审 B1 纠正）：
#   先比语义 id（id_session_new/id_list/id_load）→ 形状判别（result.sessionId
#   vs result.stopReason）→ stopReason 兜底。废除"id > ID_SESSION_NEW 一刀切"。

import autoload './protocol.vim'
import autoload './render.vim'
import autoload './presets.vim'
import autoload './diff.vim'
import autoload './sessions.vim'

var session_id = ''
var perm_pending = false       # fix-perm-option-id：**是否**有挂起的权限请求——唯一的判据。
                               # 不能用 id == 0 当「无」：claude-agent-acp 的权限请求 id 从 0 开始
                               # （真机三次全是 "id": 0），JSON-RPC 也允许 0 / 负数 / 字符串 id
var perm_id_pending: any = v:null   # 挂起请求的 id；无挂起时 v:null
# fix-perm-option-id：挂起权限的各选项。语义在 kind（ACP 枚举 allow_once / allow_always /
# reject_once / reject_always），optionId 是 agent 自定的不透明 id——答复必须回发请求里
# 真实存在的 optionId，不能预设。两个列表下标对齐（同一个 opts 两次 mapnew）
var perm_options: list<string> = []   # 各选项的 optionId（回发用）
var perm_kinds: list<string> = []     # 各选项的 kind（找允许 / 拒绝类用）
var busy = false               # 轮次进行中
const ID_INITIALIZE = 1        # 握手 id 固定分段（历史兼容，分派已改语义 id）
const ID_SESSION_NEW = 2
var id_initialize = 0
var id_session_new = 0
var id_list = 0                # M3：最近一次 session/list 请求 id
var id_load = 0                # M3：最近一次 session/load 请求 id
var list_cursor = ''           # M3：翻页游标（同一请求链）
var list_page_count = 0        # 翻页防御（上限 5）
var collected_sessions: list<dict<any>> = []  # 翻页累积
var current_preset = ''        # M3：当前 preset 名（登记与 Current 用）
var session_title = ''         # M3：session_info_update 推送的 title
var pending_load: dict<any> = {}  # M3：自动启动链挂起的 load 目标（仅 Start 阶段持有）
var loading_entry: dict<any> = {} # M3：当前 load 的目标条目（LoadEntry 设置，响应清除——verify C-1）
var load_from_registry = false   # 当前 load 是否来自登记表路径（含自动启动链）

# M4：补全数据源（available_commands_update 缓存）
var avail_cmds: list<dict<any>> = []
# M4：usage 累计（B2 统一：标准字段分别累计；used 走总量降级口径）
var usage_in = 0
var usage_out = 0
var usage_total = 0
var last_usage: dict<any> = {}
# M4：prompt 队列（B1/W2：元素=完整 blocks 快照 + sid 快照）
var queue: list<dict<any>> = []
var dequeue_timer = 0
# defer-switch-until-idle（design D1）：待切换。
#   {kind: 'load', entry: {sessionId, cwd, title, …}, from_registry: bool} 或 {kind: 'new'}
#   空 = 没有。**独立于轮次状态**——不参与 busy / 队列 / 取消的任何判断，只在轮次出口
#   （BusyClear）与两处悬空路径（QueueClear / DequeueFire 清队）被检查。
#   只能在忙时登记：不忙时带 ! 的命令直接执行，不进这个槽。
var deferred_switch: dict<any> = {}
# M4：图片附件槽
var pending_image: dict<any> = {}  # {path, b64, mime}
# M4：模式与配置（握手 new 与 load 双处解析——2026-11-20 实测 load 也返回 modes）
var modes_list: list<dict<any>> = []
var cur_mode = ''
var config_opts: list<dict<any>> = []
var id_set_mode = 0
var last_set_mode = ''
# M5 steering（add-steering design D1：四态；进程级缓存——load/new 不重置，Stop 重置）
var steer_mode = 'unknown'   # unknown | native | queued | none
var id_steer = 0
var steer_probe_fails = 0
# add-context-and-cancel：轮次取消状态（design D1）与待发上下文（design D4）
var cancelling = false       # 取消请求进行中（防重复 + stopReason 呈现区分）
var cancel_timer = 0
var pending_ctx: list<dict<any>> = []   # 待发上下文（图片槽 pending_image 保持不动——M4 契约）
var embed_ctx_capable = false # 握手 agentCapabilities.promptCapabilities.embeddedContext
# fix-user-echo（design D1/D3/D4）：本轮用户消息已本地回显。
# 真实 claude/pi 桥不推 user_message_chunk，客户端自己回显；会推回的桥（mock）
# 在本窗口内不重复显示。置位在三个「确认发出」点，清除在 BusyClear/ResetSessionState
var echoed_this_turn = false
# steering 首探在途的用户原文（design D6 的四个读写点）：首探发出时不回显，
# 成功（HandleSteerResult）或 -32601 降级（SteerQueued）时才用它回显
var steer_last_text = ''
# 回放抑制（fix-session-switch）：session/load 请求已发出、响应尚未到达——
# 期间到达的内容类 update 是 agent 重推的历史，不渲染
var suppressing_replay = false
var replay_timer = 0

export def Running(): bool
  return protocol.Running()
enddef

export def SessionId(): string
  return session_id
enddef

export def IsBusy(): bool
  return busy
enddef

# 去重窗口（render.Update 查询）：轮次进行中且本轮用户消息已本地回显——
# 此时 agent 推回的 user_message_chunk 是重复，跳过。两个条件都要：
# 只看回显位会吞掉轮次结束后的历史回放；只看 busy 会吞掉本轮尚未回显的合法推送
export def IsTurnEchoed(): bool
  return busy && echoed_this_turn
enddef

# 只读查询回显位本身（不带 busy）。「Stop 清了位」只能用它断言——IsTurnEchoed()
# 在 Stop 后因 busy 为假恒返回 false，测不到位有没有被清（复审 W2）
export def TurnEchoPending(): bool
  return echoed_this_turn
enddef

# 只读查询挂起的权限请求 id（0 = 无）。测试等「权限请求已到达」用——
# 发完立刻 AgentPermReject 会在 id 仍为 0 时执行，答复被丢弃、轮次永远挂着
export def PendingPerm(): number
  if !perm_pending
    return -1          # 对外：-1 = 无挂起（id 本身可以是 0，不能用 0 当哨兵）
  endif
  # id 的类型：规范允许 Number / String。对外统一给 number——Number 原样、String 转 number
  if type(perm_id_pending) == v:t_number
    return perm_id_pending
  endif
  return str2nr(string(perm_id_pending))
enddef

export def Title(): string
  return session_title
enddef

export def CurrentPreset(): string
  return current_preset
enddef

# M4 查询面
export def AvailableCommands(): list<dict<any>>
  return copy(avail_cmds)
enddef

export def UsageBrief(): string
  if usage_in > 0 || usage_out > 0
    return $' ⇅{usage_in}/{usage_out}'
  elseif usage_total > 0
    return $' Σ{usage_total}'
  endif
  return ''
enddef

export def QueueDepth(): number
  return len(queue)
enddef

export def PendingImage(): dict<any>
  return copy(pending_image)
enddef

# ---------- 待发上下文管理（add-context-and-cancel，spec: prod-features） ----------

export def PendingContext(): list<dict<any>>
  return copy(pending_ctx)
enddef

# 携带模式对外只读查询（测试与 :AgentConfig 类展示用）
export def ContextModeName(): string
  return ContextMode()
enddef

export def AddContext(item: dict<any>): bool
  if empty(item)
    return false
  endif
  add(pending_ctx, copy(item))
  render.ContextChanged()
  # 反馈用 echom 而非历史日志：待发区本身是可视列表，再记一行是冗余
  echom $'[agent-shell] 已加入待发上下文：{item->get("label", "?")}'
  return true
enddef

export def RemoveContext(n: number): bool
  if n < 1 || n > len(pending_ctx)
    render.Log('CTX', $'序号无效（当前 {len(pending_ctx)} 项）')
    return false
  endif
  var item = remove(pending_ctx, n - 1)
  render.ContextChanged()
  echom $'[agent-shell] 已移除待发上下文：{item["label"]}'
  return true
enddef

export def ClearContext()
  var n = len(pending_ctx)
  pending_ctx = []
  render.ContextChanged()
  echom $'[agent-shell] 已清空待发上下文（{n} 项）'
enddef

export def ListContext()
  if empty(pending_ctx)
    render.Log('CTX', '待发上下文为空')
    return
  endif
  for i in range(len(pending_ctx))
    var c = pending_ctx[i]
    render.Log('CTX', $'{i + 1}. {c["label"]}（{c->get("kind", "?")}）')
  endfor
enddef

# ---------- 启动 / 停止 ----------

export def Start(preset_name: string)
  current_preset = preset_name ==# '' ? 'mock' : preset_name
  if protocol.Running()
    render.Log('ACP', '已在运行')
    return
  endif
  var preset = presets.Resolve(preset_name)
  if empty(preset)
    # spec：agent-presets「未知名称」——报错并列出全部可用名，不 spawn
    render.Log('ERR', $'未知 agent preset：{preset_name}。可用：' .. presets.Names()->join(' '))
    return
  endif
  # steering preset 声明（add-steering design D4）
  if preset->has_key('steering')
    steer_mode = preset['steering']
  else
    steer_mode = 'unknown'
  endif
  render.Log('UI', $'--- agent-shell：启动 {preset_name}（{preset->get("desc", preset["cmd"][0])}）---')
  # vim9script funcref 类型规则（diag14 实证）：lambda 只转发 script-local def
  protocol.SetCallbacks(
    (line: string): void => OnLineCb(line),
    (line: string): void => OnStderrCb(line))
  var ok = protocol.Start(preset['cmd'])
  if !ok
    render.Log('ERR', $'agent 启动失败：{preset["cmd"][0]}（检查 PATH 与安装）')
    return
  endif
  Handshake()
enddef

# M3：无参 load 的自动启动入口（登记条目挂起，握手成功后自动 load）
export def StartWithPendingLoad(entry: dict<any>)
  pending_load = copy(entry)
  load_from_registry = true
  var preset_name = entry->get('preset', '')
  var preset = presets.Resolve(preset_name)
  if empty(preset)
    render.Log('ERR', $'登记的 preset「{preset_name}」已不存在。可用：' .. presets.Names()->join(' ') .. '（可 :AgentSessionList 重建）')
    pending_load = {}
    load_from_registry = false
    return
  endif
  Start(preset_name)
enddef

# 交互选 agent 并启动（2026-12-06：反哺自用户 vimrc 的 <leader>ap）
# - inputlist 数字选择（0/关列表 = 取消，取消不 echo 防 hit-enter 多按）
# - 运行中的 preset 标记且选中即幂等（不白白丢会话）
# - 换 agent 先 Stop 再 Start（同步 job_stop 无竞态）；选择后顺带开窗
export def Pick()
  var names = presets.Names()
  if empty(names)
    echohl WarningMsg
    echo '没有可用的 agent preset'
    echohl None
    return
  endif
  var running = protocol.Running() ? current_preset : ''
  var rows: list<string> = ['选择 agent（输入序号，0 取消）:']
  for i in range(len(names))
    var mark = names[i] ==# running ? '  <- 运行中' : ''
    add(rows, printf('%d. %s%s', i + 1, names[i], mark))
  endfor
  var choice = inputlist(rows)
  if choice < 1 || choice > len(names)
    return
  endif
  var name = names[choice - 1]
  if name ==# running
    echo $'agent「{name}」已在运行'
    return
  endif
  if running !=# ''
    Stop()
  endif
  Start(name)
  render.Open()
enddef

# protocol 行回调
def OnLineCb(line: string)
  OnLine(line)
enddef

# stderr 分级（2026-12-06：用户开 verbose 时 claude 适配器诊断日志被全染红）——
# 真实适配器 stderr 是诊断流：phase 计时/authStatus 探测等全是 DEBUG 级，
# 含真错误特征词才标 ERR，其余标 LOG（灰色）；分级词表保守（宁红勿漏）
def OnStderrCb(line: string)
  var kind = line =~? 'error\|fatal\|panic\|unhandled' ? 'ERR' : 'LOG'
  render.Log(kind, line)
enddef

export def Stop()
  protocol.Stop()
  steer_mode = 'unknown'  # 进程级重置（add-steering design D1）
  steer_probe_fails = 0
  session_id = ''
  ClearPendingPerm()
  pending_load = {}
  loading_entry = {}
  # 停 agent：关回放抑制窗并停表，不留悬挂定时器（fix-session-switch D3 第 5 项）。
  # 与下面 ResetSessionState 的先后无关（操作的状态正交）
  EndReplaySuppression()
  # 回显位在 ResetSessionState 里清（fix-user-echo design D3）——它必须在下面的
  # busy 分支**之前**执行：本函数不经 BusyClear，回显位全靠这一句清
  ResetSessionState()
  # M3（W5）：清列表数据，防 A 家 sessionId 塞给 B 家
  sessions.ClearListEntries()
  if busy
    busy = false
    render.NotifyBusyChanged()
  endif
  render.Log('ACP', '已停止')
enddef

# ---------- 握手（spec：acp-session「ACP 握手序列」） ----------

def Handshake()
  id_initialize = protocol.NextId()
  SendRaw({
    jsonrpc: '2.0', id: id_initialize, method: 'initialize',
    params: {
      protocolVersion: 1,
      clientCapabilities: {
        fs: {read_text_file: false, write_text_file: false},
        terminal: false,
      },
    },
  })
  id_session_new = protocol.NextId()
  SendRaw({
    jsonrpc: '2.0', id: id_session_new, method: 'session/new',
    # mcpServers 必带空数组：真实适配器 zod 校验（缺失 -32602）
    params: {
      cwd: getcwd(),
      mcpServers: [],
    },
  })
enddef

# ---------- prompt 与权限（spec：acp-session） ----------

# 轮次取消（add-context-and-cancel，spec: acp-session「轮次取消」）
# session/cancel 是 notification（无 id 无响应）——取消完成的唯一信号是原
# prompt 请求回 stopReason=cancelled。busy 不在此清（提前清会让队列误出队）
export def Cancel()
  if cancelling
    render.Log('UI', '取消请求已在进行中——等待 agent 停止')
    return
  endif
  if !busy || !protocol.Running()
    render.Log('UI', '当前没有进行中的轮次')
    return
  endif
  # 不走 SendRaw：其失败尾部是 BusyClear()+ScheduleDequeue()——会让「取消失败」
  # 变成「队列出队」（评审 B3）。直接判 Send 返回值；try/catch：桥死句柄未清时
  # ch_sendraw 抛异常（Send 只识别 job 被置空）
  var sent = false
  try
    sent = protocol.Send({jsonrpc: '2.0', method: 'session/cancel', params: {sessionId: session_id}})
  catch
    sent = false
  endtry
  if !sent
    render.Log('ERR', '取消请求发送失败：agent 连接已断')
    return
  endif
  cancelling = true
  # 挂起权限：规范 MUST——以 outcome=cancelled 答复（取消≠拒绝）
  if perm_pending
    SendRaw({
      jsonrpc: '2.0',
      id: perm_id_pending,
      result: {outcome: {outcome: 'cancelled'}},
    })
    ClearPendingPerm()
    render.Log('PERM', '权限请求随取消一并撤销')
  endif
  render.Log('ACP', '已请求取消，等待 agent 停止…')
  var timeout = exists('g:agent_shell_cancel_timeout') ? g:agent_shell_cancel_timeout : 8000
  cancel_timer = timer_start(timeout, CancelTimeout)
enddef

# 超时兜底（design D1）：agent 不响应 cancel——提示并清标志（允许重发）；不自动 Stop
def CancelTimeout(_: number)
  cancel_timer = 0
  if !cancelling
    return
  endif
  cancelling = false
  render.Log('UI', 'agent 未响应取消——可重试 :AgentCancel 或 :AgentStop 强制停止')
enddef

# cancelling/cancel_timer 的清理**只在此一处**（design D1 评审 W1+复审）：
# BusyClear 是所有轮次出口（stopReason / error / Stop / SendRaw 失败）的必经点，
# 收口于此天然全覆盖——四处散写漏了 HandleResponse 的 error 分支
def ClearCancelling()
  cancelling = false
  if cancel_timer != 0
    timer_stop(cancel_timer)
    cancel_timer = 0
  endif
enddef

# ---------- 回放抑制（fix-session-switch design D2 / D3） ----------
# 两桥在处理 session/load 时都会把整段历史重推一遍（协议明示为合法用途）。
# 客户端已有的记录即为准，这段回放不渲染。窗口 = 「load 请求发出」到「load 响应
# 到达」——四次真机实证回放全部在响应之前结束。关窗点见 EndReplaySuppression 的
# 各调用处（design D3 全集），本函数幂等。

# 加载期间到达的「内容类」update——窗口内只可能是回放（busy 守卫保证 load 时
# 无轮次进行）。前两种是真机实际见到的；后四种是按同一依据推断的（评审 W1）：
# 真实会话历史若含工具调用，回放时不抑制会让 diff.OnToolEvent 把历史编辑重新入队
def IsReplayKind(st: string): bool
  return st ==# 'user_message_chunk'
      \ || st ==# 'agent_message_chunk'
      \ || st ==# 'agent_thought_chunk'
      \ || st ==# 'tool_call'
      \ || st ==# 'tool_call_update'
      \ || st ==# 'plan'
enddef

def EndReplaySuppression()
  suppressing_replay = false
  if replay_timer != 0
    timer_stop(replay_timer)
    replay_timer = 0
  endif
enddef

# 兜底：load 的响应迟迟不来（agent 挂了、请求丢失）。被别的关窗点抢先关掉时静默退出；
# Stop() 之后触发也安全（只读写 script-local 变量）
def ReplayTimeout(_: number)
  replay_timer = 0
  if !suppressing_replay
    return
  endif
  EndReplaySuppression()
  # 中性文案（复审 CONCERN）：load 成功但慢于超时值时，用户会先看到这条、再看到
  # 「已恢复会话」——写成报错会让人以为加载失败
  render.Log('SESS', '会话加载响应较慢，已结束回放抑制')
enddef

export def IsSuppressingReplay(): bool
  return suppressing_replay
enddef

# 单一组包入口（add-context-and-cancel design D4，评审 B1）：只读槽组包，不清槽
# text? + 挂起图片 + 待发上下文（embed→resource 块 / text→<attached:label> 包裹）
def BuildBlocks(text: string): list<dict<any>>
  var blocks: list<dict<any>> = []
  if text !=# ''
    add(blocks, {type: 'text', text: text})
  endif
  if !empty(pending_image)
    add(blocks, {type: 'image', data: pending_image['b64'], mimeType: pending_image['mime']})
  endif
  for c in pending_ctx
    if ContextMode() ==# 'embed'
      add(blocks, {type: 'resource', resource: {uri: c['uri'], mimeType: c['mime'], text: c['text']}})
    else
      add(blocks, {type: 'text', text: $'<attached:{c["label"]}>\n{c["text"]}\n</attached>'})
    endif
  endfor
  return blocks
enddef

# 携带模式（design D4）：preset 声明 > 握手 embeddedContext 能力 > 默认 text
# claude-agent-acp 与 pi-acp 都声明 embeddedContext（2026-12-09 真机实测两者
# 均走 embed 并读出内容）；text 是给不声明该能力的桥准备的兜底
def ContextMode(): string
  var preset = presets.Resolve(current_preset)
  if !empty(preset) && preset->has_key('context_mode')
    return preset['context_mode']
  endif
  return embed_ctx_capable ? 'embed' : 'text'
enddef

# 清槽——只在「确认提交」后调用（design D4：FirePrompt / FireSteer 两处 +
# 首探成功后的 HandleSteerResult）。被拒绝/未提交的请求槽保持不动
def CommitAttachments()
  if !empty(pending_image)
    render.Log('IMG', $'附件已发送：{pending_image["path"]}（{len(pending_image["b64"])} chars）')
    pending_image = {}
  endif
  if !empty(pending_ctx)
    var labels = pending_ctx->mapnew((_: number, c: dict<any>) => c['label'])
    render.Log('CTX', $'上下文已携带 {len(pending_ctx)} 项：' .. labels->join('、'))
    pending_ctx = []
    render.ContextChanged()
  endif
enddef

export def SendPromptText(text: string)
  if !EnsureReady()
    return
  endif
  var blocks = BuildBlocks(text)
  if empty(blocks)
    return
  endif
  if busy
    # 提交成功才清槽（design D5）：入队的 blocks 快照已含附件——出队不重复携带；
    # 队列满被拒 = 未提交，附件保留。
    # 入队不回显（fix-user-echo design D2）：消息还没发出，此刻显示会让聊天
    # 记录出现一条 agent 尚未收到的消息；出队时由 FirePrompt 回显
    if Enqueue(blocks, text)
      CommitAttachments()
    endif
    return
  endif
  FirePrompt(blocks, text)
enddef

# 置位点之一（fix-user-echo design D2）：普通发送 / 队列出队 / steer queued 降级
# 的共同出口。echo_kind 由调用方按**来源**传——降级的转向走的是普通 prompt 通道，
# 但用户按的是转向键，显示成 [你·STEER]
def FirePrompt(blocks: list<dict<any>>, echo_text: string = '', echo_kind: string = '你')
  ClearCancelling()  # 新轮次起点防御（design D1）
  busy = true
  render.NotifyBusyChanged()
  if !SendRaw({
      jsonrpc: '2.0', id: protocol.NextId(), method: 'session/prompt',
      params: {sessionId: session_id, prompt: blocks},
    })
    # 发送失败：SendRaw 内已 [ERR] + BusyClear。不回显、不置位、不 Commit——
    # 附件留在待发区（符合「未成功提交不清空」），连上后可直接重发
    return
  endif
  # 用户已在新会话里说话——回放必然结束，提前关窗（fix-session-switch design D3 第 3 项）。
  # 放在确认发出之后：没发出去就不改状态
  EndReplaySuppression()
  # 回显必须在 CommitAttachments 之前（design D2/W7）：Commit 会触发
  # ContextChanged 原地删插 [CTX] 块并调 input_lnum，实测「回显 → Commit」锚点正确
  render.EchoUser(echo_kind, echo_text)
  # 仅附件无文字 → 不置位（design D6b）：没有可去重的本地回显，
  # agent 推回的图片占位等说明照常显示
  echoed_this_turn = echo_text !=# ''
  CommitAttachments()  # 唯一 Commit 点：普通发送 / 队列出队 / steer queued 降级共同出口
enddef

# M4 队列（design D2：B1/W2/W7）
# 返回是否成功入队（add-context-and-cancel：满队被拒时调用方不清附件槽）
# 条目带 text（用户原文）：出队时由 FirePrompt 回显（入队时不回显）
def Enqueue(blocks: list<dict<any>>, text: string = ''): bool
  var max = exists('g:agent_shell_queue_max') ? g:agent_shell_queue_max : 5
  if len(queue) >= max
    render.Log('QUEUE', $'队列已满（上限 {max}），本条被拒——请先 :AgentQueueClear')
    if !empty(pending_ctx) || !empty(pending_image)
      render.Log('QUEUE', '附件已保留在待发区')
    endif
    return false
  endif
  add(queue, {blocks: copy(blocks), sid: session_id, text: text})
  var n_att = len(pending_ctx) + (empty(pending_image) ? 0 : 1)
  var att_note = n_att > 0 ? $'（含附件 {n_att} 项）' : ''
  render.Log('QUEUE', $'排队中（待发 {len(queue)} 条）{att_note}——轮次结束自动发送')
  return true
enddef

export def QueueClear()
  var n = len(queue)
  if dequeue_timer != 0
    timer_stop(dequeue_timer)
    dequeue_timer = 0
  endif
  queue = []
  render.Log('QUEUE', $'已清空队列（{n} 条）')
  # defer-switch-until-idle design D2（评审 W1 的悬空路径 1）：150ms 出队窗口内清队——
  # 停表之后不会再进 BusyClear，待切换会永久悬空。此时轮次已结束（!busy）、队列也空了，
  # 「排的话说完再切」的条件已满足 → 立即执行。n > 0：对着空队列清一次不该触发
  if n > 0 && !busy
    RunDeferredSwitch()
  endif
enddef

# BusyClear 收口：出队（单例 timer 150ms）
def ScheduleDequeue()
  if !empty(queue) && dequeue_timer == 0
    dequeue_timer = timer_start(150, (t: number) => DequeueFire(t))
  endif
enddef

def DequeueFire(_: number)
  dequeue_timer = 0
  # 三重守卫（B1）：Running + 非 busy + 队首 sid == 当前会话
  if !protocol.Running() || busy || empty(queue)
    queue = []
    render.Log('QUEUE', '会话已变化，队列已清空')
    # defer-switch-until-idle design D2（悬空路径 2）：进程没了（绕过 Stop 的
    # protocol.Stop）→ 这里清队 return、不开新一轮，待切换没人管。只在**不忙且
    # agent 已停**时补调（RunDeferredSwitch 会因 !Running 放弃并提示）——
    # 不能无条件调：150ms 内用户发了新消息令 busy = true 时也会进这个分支
    if !busy && !protocol.Running()
      RunDeferredSwitch()
    endif
    return
  endif
  if queue[0]['sid'] !=# session_id
    queue = []
    render.Log('QUEUE', '会话已切换，队列已清空（不串发到新会话）')
    return
  endif
  var item = remove(queue, 0)
  render.Log('QUEUE', $'出队发送（剩余 {len(queue)}）')
  # 出队才回显（fix-user-echo design D2）：与实际发送顺序一致——
  # 聊天里是「排队中 →（前一轮结束）→ [你] 消息 → 回答」
  FirePrompt(item['blocks'], item->get('text', ''))
enddef

# 挂起权限的全部状态在此收口清理（fix-perm-option-id）：perm_id_pending 的 4 个清零点
# 都走这里——只在 PermAnswer 里清新增的两个列表的话，Stop / Cancel / 轮次结束会残留上一轮的选项
def ClearPendingPerm()
  perm_pending = false
  perm_id_pending = v:null
  perm_options = []
  perm_kinds = []
enddef

# 返回请求里第一个 kind 以 prefix 开头的选项的 optionId；没有 → ''
# （用 stridx 做前缀匹配，不引入正则）
export def FirstOptionKind(prefix: string): string
  for i in range(len(perm_kinds))
    if stridx(perm_kinds[i], prefix) == 0
      return perm_options[i]
    endif
  endfor
  return ''
enddef

# 「允许」：回发第一个允许类选项的真实 optionId。请求里没有允许类 → 提示且不发——
# 不回退到任何预设值，那等于回发一个不存在的选项
export def PermAllow()
  if !perm_pending
    render.Log('UI', '当前没有挂起的权限请求')
    return
  endif
  var oid = FirstOptionKind('allow')
  if oid ==# ''
    render.Log('PERM', '请求里没有允许类选项，未发送')
    return
  endif
  PermAnswer(oid)
enddef

export def PermReject()
  if !perm_pending
    render.Log('UI', '当前没有挂起的权限请求')
    return
  endif
  var oid = FirstOptionKind('reject')
  if oid ==# ''
    render.Log('PERM', '请求里没有拒绝类选项，未发送')
    return
  endif
  PermAnswer(oid)
enddef

export def PermAnswer(optionId: string)
  if !perm_pending
    # spec：「无挂起请求时误触」——提示且不发消息
    render.Log('UI', '当前没有挂起的权限请求')
    return
  endif
  SendRaw({
    jsonrpc: '2.0',
    id: perm_id_pending,
    result: {outcome: {outcome: 'selected', optionId: optionId}},
  })
  render.Log('PERM', $'已答复：{optionId}')
  ClearPendingPerm()
enddef

# ---------- M3：list / load / new（sessions.vim 高层操作转发） ----------

export def RequestList()
  collected_sessions = []
  list_page_count = 0
  RequestListPage('')
enddef

def RequestListPage(cursor: string)
  var params: dict<any> = {}
  if cursor !=# ''
    params['cursor'] = cursor
  endif
  id_list = protocol.NextId()
  SendRaw({jsonrpc: '2.0', id: id_list, method: 'session/list', params: params})
enddef

export def LoadEntry(entry: dict<any>, from_registry: bool)
  load_from_registry = from_registry
  var sid = entry->get('sessionId', '')
  if sid ==# ''
    render.Log('SESS', '条目缺少 sessionId')
    return
  endif
  loading_entry = copy(entry)  # verify C-1：load 目标跟踪（响应时取 title/cwd/RemoveEntry）
  var cwd = entry->get('cwd', '') !=# '' ? entry['cwd'] : getcwd()
  id_load = protocol.NextId()
  # 先关上一次的窗（停旧定时器——连续两次 load 时不先关会泄漏它）
  EndReplaySuppression()
  if !SendRaw({
      jsonrpc: '2.0', id: id_load, method: 'session/load',
      params: {sessionId: sid, cwd: cwd, mcpServers: []},
    })
    return  # 没发出去：不开窗（复审建议——ch_sendraw 抛异常时也不遗留挂窗）
  endif
  # 开窗（fix-session-switch design D2）：回放从现在开始，到 load 响应到达为止。
  # 超时每次开窗时读取（不做模块级缓存——测试要能调小）；vim9 下直接读未定义的
  # g: 报 E121，所以 exists() 判默认
  suppressing_replay = true
  var timeout = exists('g:agent_shell_replay_timeout') ? g:agent_shell_replay_timeout : 3000
  replay_timer = timer_start(timeout, (t: number) => ReplayTimeout(t))
enddef

export def RequestNew()
  # 主动 new：走自增段 id，与首握手（id_session_new）可区分（design D7）
  var new_id = protocol.NextId()
  SendRaw({
    jsonrpc: '2.0', id: new_id, method: 'session/new',
    params: {cwd: getcwd(), mcpServers: []},
  })
enddef

# ---------- OnLine 分发（spec: acp-transport「请求 id 关联」） ----------

def OnLine(line: string)
  # 噪音行容错：非 JSON 行/解析失败一律忽略不中断
  var ok = true
  try
    var parsed = json_decode(line)
    if type(parsed) == v:t_dict
      Dispatch(parsed)
    endif
  catch
    ok = false
  endtry
enddef

# 回放/测试专用入口（add-traffic-replay D2）：正常流程经 protocol 回调；
# export 后 autoload 自动注册 agent_shell#session#Dispatch 全局名
export def Dispatch(msg: dict<any>)
  if msg->has_key('method')
    if msg['method'] ==# 'session/update'
      HandleUpdate(msg['params'])
    elseif msg['method'] ==# 'session/request_permission'
      HandlePermission(msg)
    endif
    # 其他通知：静默跳过，前向兼容
  elseif msg->has_key('id')
    HandleResponse(msg)
  endif
enddef

# update 分发：render 先渲染、diff 后入队打标
def HandleUpdate(params: any)
  var upd = params->get('update', {})
  var st = upd->get('sessionUpdate', '')
  # 回放抑制（fix-session-switch design D2）：session/load 请求已发出、响应尚未到达
  # 期间，内容类 update 是 agent 重推的历史——不渲染、不进 diff 队列。
  # EndStream 不能省：回放若夹在流式块中间到达（旧轮次的尾巴），不收尾会让块悬挂。
  # usage / session_info / available_commands_update 不在名单里，照常走下面的分支
  if suppressing_replay && IsReplayKind(st)
    render.EndStream()
    return
  endif
  render.Update(upd)
  if st ==# 'tool_call' || st ==# 'tool_call_update'
    diff.OnToolEvent(upd)
  elseif st ==# 'session_info_update'
    # M3（design D7）：桥推 title（M2 抓包实证此 update 存在）
    var t = upd->get('title', '')
    if t !=# ''
      session_title = t
    endif
  elseif st ==# 'available_commands_update'
    # M4：命令表缓存（补全数据源）
    avail_cmds = upd->get('availableCommands', [])
  elseif st ==# 'usage_update'
    AccumulateUsage(upd)
  endif
enddef

# M4 usage 累计（B2 统一：标准字段优先分别累计；used 走总量口径）
def AccumulateUsage(upd: dict<any>)
  last_usage = copy(upd)
  var it = upd->get('inputTokens', -1)
  var ot = upd->get('outputTokens', -1)
  if it >= 0 && ot >= 0
    usage_in += it
    usage_out += ot
  else
    var used = upd->get('used', -1)
    if used >= 0
      usage_total += used
    endif
  endif
enddef

export def ShowUsage()
  if usage_in > 0 || usage_out > 0
    render.Log('USE', $'累计 in={usage_in} out={usage_out}')
  elseif usage_total > 0
    render.Log('USE', $'累计 total={usage_total}（总量口径——agent 未提供输入/输出拆分）')
  else
    render.Log('USE', '尚无用量数据')
  endif
  if !empty(last_usage)
    var it = last_usage->get('inputTokens', -1)
    var ot = last_usage->get('outputTokens', -1)
    if it >= 0 && ot >= 0
      render.Log('USE', $'最近一轮 in={it} out={ot}')
    else
      render.Log('USE', $'最近一轮 used={last_usage->get("used", "?")}')
    endif
  endif
enddef

def HandleResponse(msg: dict<any>)
  var id = msg['id']
  if msg->has_key('error')
    var err = msg['error']
    # fix-busy-and-ctx-anchors design D1：错误分支链的末尾是 BusyClear()——它不只清
    # busy，还 EndStream / 清取消状态 / 清回显位 / 触发队列出队。**只有轮次请求
    # （prompt）的失败才意味着轮次结束**；独立于轮次的请求失败时必须 return，
    # 否则会把进行中轮次的一整套状态清掉（实测：随后 busy 守卫失效，轮次中能切换
    # 会话）。id_steer 早有 return；list / load / set_mode 此前漏了。
    # 日后再加新的独立请求，其错误分支也要记得 return。
    if id == id_list
      render.Log('ERR', $'session/list 失败：{err->get("message", "")}')
      return
    elseif id == id_load
      render.Log('ERR', $'session/load 失败（{err->get("code", "?")}）：{err->get("message", "")}')
      # load 失败也要关回放抑制窗（fix-session-switch design D3 第 2 项）：
      # agent 不会为失败的 load 推任何后续消息，不关窗口和定时器就悬挂到超时
      EndReplaySuppression()
      # verify C-1 修正：原 `!empty(pending_load) == false` 为反转条件（偶然正确）——
      # 登记表路径失败 → 清除条目（spec：失效条目降级）
      if load_from_registry && !empty(loading_entry)
        sessions.RemoveEntry(loading_entry->get('sessionId', ''))
        render.Log('SESS', '登记条目已失效并清除（可 :AgentSessionList 重建）')
      endif
      loading_entry = {}
      load_from_registry = false
      return  # 不走末尾 BusyClear：load 独立于轮次——慢 load 的 error 可能在新轮次期间才到
    elseif id == id_session_new
      # spec：「session/new 被拒绝」——错误呈现，不进入可用会话
      render.Log('ERR', $'session/new 被拒绝（{err->get("code", "?")}）：{err->get("message", "")}')
    elseif id == id_steer
      HandleSteerError(err)
      return  # C-3：steer 错误不走末尾 BusyClear（挂起轮不受影响——spec R3-3）
    elseif id == id_set_mode
      render.Log('MODE', $'模式切换被拒（{err->get("code", "?")}）：{err->get("message", "")}')
      return  # 不走末尾 BusyClear：模式切换独立于轮次，被拒不影响进行中的轮次
    elseif id == id_initialize
      render.Log('ERR', $'initialize 失败：{err->get("message", "")}')
    else
      render.Log('ERR', $'请求失败（id={id}）：{err->get("message", "")}')
      # W6：queued steering 假阳性——专门提示
      if steer_mode ==# 'queued' && steer_queued_ctx
        render.Log('STEER', '该 agent 可能不支持排队（steering 降级后 prompt 被拒）——建议检查 preset steering 声明')
        steer_queued_ctx = false
      endif
    endif
    BusyClear()
    return
  endif
  var result = msg->get('result', {})

  # ---- M3 分派顺序（design D7）：语义 id 优先 ----
  if id == id_list
    HandleListResult(result)
    return
  endif
  if id == id_load
    HandleLoadResult(result)
    return
  endif
  if id == id_set_mode
    cur_mode = last_set_mode  # 成功后当前模式刷新
    render.Log('MODE', $'模式已切换：{cur_mode}')
    return
  endif
  if id == id_steer
    HandleSteerResult(result)
    return
  endif
  if id == id_session_new && type(result) == v:t_dict && result->has_key('sessionId')
    session_id = result['sessionId']
    render.Log('ACP', $'session 建立成功：{session_id}')
    ParseModes(result)
    ResetSessionState()  # M4：新会话边界（W1：usage 重置；空队列清理无害）
    # 换到新会话：关掉上一个会话可能残留的回放抑制窗（fix-session-switch design D3
    # 第 4 项）。必须在下面的自动 load 之前——先关旧的，LoadEntry 再开新窗。
    # 握手会话的 available_commands_update 会在开窗之后到达，但它不是关窗信号，照常渲染
    EndReplaySuppression()
    sessions.Register(current_preset, session_id, session_title, getcwd())
    # 自动启动链：握手完成 → 触发挂起的 load（design D4 三段链第三段）
    if !empty(pending_load)
      var entry = pending_load
      pending_load = {}
      render.Log('SESS', $'握手完成，加载登记会话「{entry->get("title", "")}」…')
      LoadEntry(entry, true)
    endif
    return
  endif
  if id == id_initialize
    render.Log('ACP', '握手完成')
    # steering 能力声明（add-steering W4：claude 实测 _meta.steering.supported）
    var meta = type(result) == v:t_dict ? result->get('_meta', {}) : {}
    if type(meta) == v:t_dict
      var st = meta->get('steering', {})
      if type(st) == v:t_dict && st->get('supported', false) == true
        steer_mode = 'native'
      endif
    endif
    # embeddedContext 能力声明（add-context-and-cancel design D4）：claude 桥实测
    # {promptCapabilities:{image:true, embeddedContext:true}}——嵌套在 agentCapabilities
    # 内（两桥样本实证）；pi-acp 同样声明 embeddedContext:true（2026-12-09 完整握手
    # 实证）。不声明该能力的桥 → 默认 text 模式
    var caps = type(result) == v:t_dict ? result->get('agentCapabilities', {}) : {}
    var pc = type(caps) == v:t_dict ? caps->get('promptCapabilities', {}) : {}
    embed_ctx_capable = type(pc) == v:t_dict && pc->get('embeddedContext', false) == true
    return
  endif

  # ---- 形状判别（自增段：主动 new / 轮次结束） ----
  if type(result) == v:t_dict && result->has_key('sessionId') && id != id_load
    # 主动 :AgentSessionNew 的响应
    session_id = result['sessionId']
    session_title = ''
    ParseModes(result)
    ResetSessionState()
    EndReplaySuppression()  # 换到全新会话：关回放抑制窗（fix-session-switch D3 第 4 项）
    render.Log('SESS', $'── 新会话 ── {session_id}')
    sessions.Register(current_preset, session_id, session_title, getcwd())
    return
  endif
  if type(result) == v:t_dict && result->has_key('stopReason')
    var stop = result['stopReason']
    # 先读 cancelling 定文案，再 BusyClear 清标志（顺序反了文案永远「轮次结束」）
    var was_cancelling = cancelling
    # visual-hierarchy D3：轮次分隔线——调在两条文案之前，「已取消」与「结束」共用
    # （取消也是一轮结束，且取消路径常是流式块还开着的那条）。只在 stopReason 分支加：
    # SendRaw 失败 / prompt error 出口不是「一轮结束」
    render.Separator()
    if was_cancelling || stop ==# 'cancelled'
      render.Log('ACP', $'轮次已取消 stopReason={stop}')
    else
      render.Log('ACP', $'轮次结束 stopReason={stop}')
    endif
    ClearPendingPerm()  # W-5：挂起轮结束（含 steer 注入）关权限残留窗口
    steer_queued_ctx = false  # 轮次完成清 steer 语境
    BusyClear()
    return
  endif
  # 未知形状：静默（前向兼容）
enddef

def HandleListResult(result: any)
  var r = type(result) == v:t_dict ? result : {}
  var page = r->get('sessions', [])
  if type(page) == v:t_list
    collected_sessions += page
  endif
  var cursor = r->get('nextCursor', '')
  if cursor !=# '' && type(cursor) == v:t_string && list_page_count < 5
    list_page_count += 1
    RequestListPage(cursor)  # 同一请求链：每页更新 id_list
    return
  endif
  sessions.RenderList(collected_sessions)
enddef

def HandleLoadResult(result: any)
  # 回放抑制的主关窗点（fix-session-switch design D3 第 1 项）：load 的响应到了，
  # 回放必然结束（四次真机实证：回放全部在响应之前）。先关窗再做事——
  # 万一后面早退，窗口也不能留着
  EndReplaySuppression()
  var r = type(result) == v:t_dict ? result : {}
  var new_sid = r->get('sessionId', '')
  # 类型检查不能省（评审 W2 实测）：{sessionId: v:null} 时 ->get() 返回 v:null，
  # 下面 ==# '' 为假却不是字符串，赋给 string 变量报 E1012
  if type(new_sid) != v:t_string
    new_sid = ''
  endif
  if new_sid ==# ''
    # ① 回退到请求里的 sessionId（fix-session-switch design D1）：pi-acp 的 load
    # 响应不带 sessionId。客户端自己发的请求，知道要加载谁；agent 接受了（没回
    # error），加载的就是这个会话。此前这里是「警告 + return」——id 不更新，之后
    # 所有 prompt 都还带着旧会话的 id 发出去，pi 上的切换从来没有真正生效过
    new_sid = loading_entry->get('sessionId', '')
  endif
  if type(new_sid) != v:t_string || new_sid ==# ''
    render.Log('ERR', '无法确定加载的会话（响应与条目都缺 sessionId）——会话保持不变')
    loading_entry = {}
    load_from_registry = false
    return
  endif
  session_id = new_sid
  ParseModes(r)  # M4：2026-11-20 实测 load 也返回 modes
  ResetSessionState()
  # verify C-1：title/cwd 从 loading_entry 取（原 pending_load 响应时恒空 → title 丢失）
  var title = loading_entry->get('title', '')
  var shown = title ==# '' ? strpart(new_sid, 0, 8) .. '…' : title
  render.Log('SESS', $'已恢复会话：{shown}（{strpart(new_sid, 0, 8)}…）')
  # 重登记的 cwd：条目的 cwd 非空时用它（会话的原始目录——在 X 恢复了 Y 的会话，
  # 它仍属于 Y）；**为空时回退 getcwd()**（公共区的旧条目在哪个目录被恢复，从此属于
  # 那个目录）。此前写的是 ->get('cwd', getcwd())——键存在但为空串时返回空串，
  # 条目会永远留在公共区。type() 保护：手工编辑的登记表可能写出 "cwd": null
  var entry_cwd = loading_entry->get('cwd', '')
  if type(entry_cwd) != v:t_string || entry_cwd ==# ''
    entry_cwd = getcwd()
  endif
  sessions.Register(current_preset, new_sid, title, entry_cwd)
  loading_entry = {}
  pending_load = {}
  load_from_registry = false
enddef

def BusyClear()
  if busy
    busy = false
    render.NotifyBusyChanged()
  endif
  # 轮次结束收尾流式块（防跨轮次悬挂拼接）+ 复位围栏状态（visual-hierarchy D6：
  # in_code 跨流式块保留，只有轮次真正结束才清）
  render.EndTurn()
  ClearCancelling()  # 轮次出口必经点——取消状态在此收口清理（design D1）
  # 清回显位（fix-user-echo design D3）：不清的话下一轮 agent 推回的用户消息
  # 会被误吞。真实桥不推所以察觉不到，会推的桥（mock）下一轮就丢回显
  echoed_this_turn = false
  ScheduleDequeue()  # M4：轮次结束→队列依序接力
  # defer-switch-until-idle design D2：排在 ScheduleDequeue **之后**——
  # 队列非空时 RunDeferredSwitch 直接 return（排队消息先发，那一轮的 BusyClear 会再回来）
  RunDeferredSwitch()
enddef

# ---------- 待切换（defer-switch-until-idle） ----------

# 登记时给用户看的标签
def DeferredLabel(target: dict<any>): string
  if target->get('kind', '') ==# 'new'
    return '新会话'
  endif
  var e = target->get('entry', {})
  var title = e->get('title', '')
  if title !=# ''
    return title
  endif
  return strpart(e->get('sessionId', ''), 0, 8)
enddef

# 登记待切换（覆盖前次）。sessions.vim 的 busy 分支调用——只能从那里进
export def DeferSwitch(kind: string, entry: dict<any> = {}, from_registry: bool = false)
  deferred_switch = {kind: kind, entry: copy(entry), from_registry: from_registry}
  render.Log('SESS', $'⏳ 轮次结束后切换到 {DeferredLabel(deferred_switch)}（:AgentSessionLoad cancel 取消）')
  render.NotifyBusyChanged()
enddef

export def CancelDeferredSwitch(): bool
  if empty(deferred_switch)
    render.Log('SESS', '没有待切换')
    return false
  endif
  deferred_switch = {}
  render.Log('SESS', '已取消待切换')
  render.NotifyBusyChanged()
  return true
enddef

export def HasDeferredSwitch(): bool
  return !empty(deferred_switch)
enddef

# 轮次出口调用（BusyClear / QueueClear / DequeueFire 清队分支）
def RunDeferredSwitch()
  if empty(deferred_switch)
    return
  endif
  # 排队的消息还没发完：DequeueFire 会开新一轮，那一轮的 BusyClear 会再回到这里
  if !empty(queue)
    return
  endif
  var target = deferred_switch
  # **先清槽再发**（design D3）：主动 RequestNew() 被拒时错误响应落进 HandleResponse
  # 的 else 分支 → BusyClear() → 又回到这里；槽不清会「执行 → 被拒 → 再执行」地循环。
  # LoadEntry 失败走 id_load 分支（有 return），不清槽则下一轮结束会把失败的 load 重发
  deferred_switch = {}
  render.NotifyBusyChanged()
  if !protocol.Running()
    render.Log('SESS', '待切换放弃：agent 已停止')
    return
  endif
  render.Log('SESS', $'轮次已结束，切换到 {DeferredLabel(target)}')
  if target->get('kind', '') ==# 'new'
    RequestNew()
  else
    # from_registry 透传：来自登记表的目标照常走「失效条目降级」
    LoadEntry(target->get('entry', {}), target->get('from_registry', false))
  endif
enddef

# M4 会话边界统一清理（design B1①/W1）：队列/附件/usage
def ResetSessionState()
  # defer-switch-until-idle design D6：4 处调用者（Stop / 握手 new / 主动 new /
  # HandleLoadResult）都是会话边界——agent 停了或会话已经变了，待切换没有意义。
  # 要刷 statusline：Stop() 里本函数在 if busy **之前**，不忙时进来没人替它重画
  if !empty(deferred_switch)
    deferred_switch = {}
    render.Log('SESS', '待切换已清除')
    render.NotifyBusyChanged()
  endif
  # 会话切换收尾流式块（防跨会话悬挂拼接）+ 复位围栏状态（visual-hierarchy D6）
  render.EndTurn()
  ClearCancelling()  # 会话切换也清取消状态（防御）
  # 清回显位（fix-user-echo design D3）——两个理由：
  # ① 会话切换不经过 BusyClear，新会话的历史回放不该被上一个会话的回显位吞掉
  # ② **Stop() 路径靠这里清位**：Stop 不经 BusyClear，且它在置 busy=false 之前
  #    先调本函数——这个先后顺序是设计依赖，不要把 ResetSessionState 挪到 busy
  #    分支之后（否则残留位会在 Stop 后存活，下次 busy 变真时吞掉那一轮的推回）
  echoed_this_turn = false
  if dequeue_timer != 0
    timer_stop(dequeue_timer)
    dequeue_timer = 0
  endif
  if !empty(queue)
    render.Log('QUEUE', $'会话已结束，队列清空（{len(queue)} 条）')
    queue = []
  endif
  if !empty(pending_image)
    render.Log('IMG', '会话已结束，挂起附件清除')
    pending_image = {}
  endif
  if !empty(pending_ctx)
    render.Log('CTX', $'会话已切换，待发上下文清空（{len(pending_ctx)} 项）')
    pending_ctx = []
    render.ContextChanged()
  endif
  usage_in = 0
  usage_out = 0
  usage_total = 0
enddef

# ---------- 权限 ----------

def HandlePermission(msg: dict<any>)
  perm_pending = true
  perm_id_pending = msg['id']
  var opts = msg['params']->get('options', [])
  # 两个列表下标对齐：同一个 opts 两次 mapnew
  perm_options = opts->mapnew((_: number, o: dict<any>): string => o->get('optionId', ''))
  perm_kinds = opts->mapnew((_: number, o: dict<any>): string => o->get('kind', ''))
  # 选项名的回退链 text → name → optionId：两个真实桥（claude-agent-acp / pi-acp）发 name，
  # mock 发 text。**逐个判空**——get('text', 默认) 在键存在但值为空串时不回退
  var names = opts->mapnew((_: number, o: dict<any>): string => {
    var t = o->get('text', '')
    if t !=# ''
      return t
    endif
    var n = o->get('name', '')
    if n !=# ''
      return n
    endif
    return o->get('optionId', '?')
  })
  # 行文本是 27 处代码的锚（Agent 请求权限）——不改
  render.Log('PERM', 'Agent 请求权限 → y 允许 / n 拒绝  [' .. names->join(' | ') .. ']')
enddef

# ---------- 内部 ----------

def EnsureReady(): bool
  if !protocol.Running()
    render.Log('ERR', 'agent 未启动，先 :AgentStart [preset]')
    return false
  endif
  if session_id == ''
    render.Log('ERR', '会话尚未建立（握手未完成）')
    return false
  endif
  return true
enddef

# ---------- M5 steering（add-steering design D1/D2） ----------

# 入口：BuildBlocks 只读组包（不清槽）；分派按 steer_mode×busy 矩阵。
# 清槽时机（add-context-and-cancel design D4，评审 B1+复审）：原实现在能力判定
# **之前**清 pending_image——none 拒绝时图静默丢失（M5-a 遗留 bug）。现在 Commit
# 收口在「真正发出」处：FireSteer（native）/ 首探成功后的 HandleSteerResult /
# -32601 降级经 SteerQueued→FirePrompt。被拒绝或探测失败的请求槽保持不动
export def SteerText(text: string)
  if !EnsureReady()
    return
  endif
  var blocks = BuildBlocks(text)
  if empty(blocks)
    render.Log('STEER', '输入区为空')
    return
  endif
  # preset 显式声明优先（Start 时已写入 steer_mode）
  if steer_mode ==# 'none'
    render.Log('STEER', '该 agent 不支持转向（preset 声明 none）——用普通 <CR> 发送')
    return
  endif
  if steer_mode ==# 'native'
    FireSteer(blocks, text)
    return
  endif
  if steer_mode ==# 'queued'
    SteerQueued(blocks, text)
    return
  endif
  # unknown：首探（idle 也探——B1' 裁决）——回显与 Commit 都延迟到结果确认
  # （发出时不 Commit：探测失败附件不能凭空丢——复审 FAIL 项；
  #   发出时也不回显：探测失败则消息没发出去——fix-user-echo design D2）
  steer_last_blocks = copy(blocks)
  steer_last_text = text  # 成功 / 降级时才用它回显（design D6 读写点 ①）
  id_steer = protocol.NextId()
  SendRaw({
    jsonrpc: '2.0', id: id_steer, method: '_session/steering',
    params: {sessionId: session_id, prompt: blocks},
  })
enddef

var steer_last_blocks: list<dict<any>> = []  # 首探降级重发用

# 置位点之一（fix-user-echo design D2）：native 直发
def FireSteer(blocks: list<dict<any>>, text: string)
  id_steer = protocol.NextId()
  if !SendRaw({
      jsonrpc: '2.0', id: id_steer, method: '_session/steering',
      params: {sessionId: session_id, prompt: blocks},
    })
    return  # 发送失败：不 Commit、不回显、不置位（附件留在待发区）
  endif
  # 空闲态转向不经过 FirePrompt——这里也要关回放抑制窗（评审 W4）
  EndReplaySuppression()
  # 回显用户原文而非 blocks（design D6）：text 模式下附件正文会拼进 text block，
  # 从 blocks 取会把几十 KB 的附件当成用户消息显示出来
  render.EchoUser('你·STEER', text)
  echoed_this_turn = text !=# ''
  CommitAttachments()  # native 直发——确认提交点（design D4）
enddef

var steer_queued_ctx = false  # W6：当前 prompt 错误是否源于 steer 降级

# 自身不回显、不 Commit（fix-user-echo design D2 复审：双显风险）——
# 原文与样式交给 FirePrompt，由它统一回显一次
def SteerQueued(blocks: list<dict<any>>, text: string)
  steer_queued_ctx = true
  # W-2：客户端队列非空时交错警告
  if busy && !empty(queue)
    render.Log('STEER', $'注意：客户端队列 {len(queue)} 条将与桥端排队交错发送')
  endif
  if busy
    render.Log('STEER', '排队语义：已交由 agent 服务端排队')
  else
    render.Log('STEER', '排队语义：空闲态按普通消息发送')
  endif
  # 样式按**来源**定（用户按的是转向键）而非按通道定——FirePrompt 不知道自己
  # 源自转向，所以由这里传。既有 steer_queued_ctx 是给错误呈现用的，不兼作样式
  FirePrompt(blocks, text, '你·STEER')
enddef

def HandleSteerResult(result: any)
  # 首探成功 = 转向已生效，同样要关回放抑制窗（评审 W4：这条路径不经过 FirePrompt/
  # FireSteer 的关窗点）。startedNewTurn 的时序成立——stdout 按行同步分发，这里的
  # 关窗先于该轮的第一条 chunk
  EndReplaySuppression()
  var r = type(result) == v:t_dict ? result : {}
  var outcome = r->get('outcome', '')
  var was_probe = steer_mode ==# 'unknown'
  steer_mode = 'native'
  steer_probe_fails = 0
  if was_probe && !empty(steer_last_blocks)
    # 首探成功 = 确认发出：此刻才回显（design D6 读写点 ②）
    render.EchoUser('你·STEER', steer_last_text)
    echoed_this_turn = steer_last_text !=# ''
  endif
  steer_last_blocks = []
  steer_last_text = ''
  # 首探成功 = 确认提交——此刻才 Commit（design D4 复审修正）。
  # 只在 was_probe 时 Commit：native 态的 FireSteer 已 Commit（槽已空，再 Commit
  # 是空操作）——但若首探期间用户又注入了新附件，无条件 Commit 会误清它们
  # （它们不在首探快照里）。was_probe 守卫把 Commit 严格限定在首探路径
  if was_probe
    CommitAttachments()
  endif
  if outcome ==# 'injected'
    render.Log('STEER', '↪ 已注入当前轮次')
  elseif outcome ==# 'startedNewTurn'
    render.Log('STEER', '↪ 已开启新轮次')
    busy = true  # 桥自起轮——客户端 busy 对齐
    render.NotifyBusyChanged()
  else
    render.Log('STEER', $'↪ 未知响应：{json_encode(r)}')
  endif
enddef

def HandleSteerError(err: dict<any>)
  if err->get('code', 0) == -32601
    # 方法不存在 → 降级 queued + 重发本次内容（快照经 FirePrompt 单次 Commit）
    steer_mode = 'queued'
    steer_probe_fails = 0
    render.Log('STEER', 'agent 不支持 steering 方法——降级为服务端排队语义')
    if !empty(steer_last_blocks)
      var blocks = steer_last_blocks
      var text = steer_last_text  # design D6 读写点 ③：降级路径的原文从这里取
      steer_last_blocks = []
      steer_last_text = ''
      SteerQueued(blocks, text)
    endif
    return
  endif
  # 其他错误：清快照与原文、槽不动——附件保留（spec「未成功提交不清空」）。
  # 消息没发出，不回显（design D6 读写点 ④）
  if !empty(steer_last_blocks)
    steer_last_blocks = []
    if !empty(pending_ctx) || !empty(pending_image)
      render.Log('STEER', '附件已保留在待发区')
    endif
  endif
  steer_last_text = ''
  # 取消期间到达的 steer 错误不计入探测收敛（design D3：轮次被取消导致的
  # 错误不是能力信号，防 steering 假降级）
  if cancelling
    render.Log('ERR', $'steering 失败（{err->get("code", "?")}）：{err->get("message", "")}（轮次取消中，不计入能力探测）')
    return
  endif
  steer_probe_fails += 1
  render.Log('ERR', $'steering 失败（{err->get("code", "?")}）：{err->get("message", "")}')
  if steer_probe_fails >= 3
    steer_mode = 'none'
    render.Log('STEER', '连续探测失败——标记为不支持（可用 preset steering 声明覆盖）')
  endif
enddef

# queued 假阳性：session/prompt 报错时的专门提示挂在 FirePrompt 的失败呈现外——
# 由 HandleResponse 既有 error 分支呈现；此处只拦 steer 语境
# （实现从简：queued 模式下 prompt 错误统一呈现 + W6 提示行）

# M4：modes/configOptions 解析（握手 new 与 load 双处——D4 + 2026-11-20 实测）
def ParseModes(result: dict<any>)
  var m = result->get('modes', {})
  if type(m) == v:t_dict
    var cur = m->get('currentModeId', '')
    var avail = m->get('availableModes', [])
    if type(avail) == v:t_list && !empty(avail)
      modes_list = avail
      cur_mode = cur
    endif
  endif
  var co = result->get('configOptions', [])
  if type(co) == v:t_list && !empty(co)
    config_opts = co
  endif
enddef

export def ShowModes()
  if empty(modes_list)
    render.Log('MODE', '当前 agent 未提供模式列表')
    return
  endif
  for m in modes_list
    var mark = m->get('id', '') ==# cur_mode ? ' *' : ''
    render.Log('MODE', $'{m->get("id", "?")}{mark} — {m->get("name", "")}：{m->get("description", "")}')
  endfor
enddef

export def SetMode(mode_id: string)
  if empty(modes_list)
    render.Log('MODE', '当前 agent 未提供模式列表')
    return
  endif
  var valid = false
  for m in modes_list
    if m->get('id', '') ==# mode_id
      valid = true
      break
    endif
  endfor
  if !valid
    var names = modes_list->mapnew((_: number, m: dict<any>) => m->get('id', '?'))
    render.Log('MODE', $'无效模式：{mode_id}。可选：' .. names->join(' | '))
    return
  endif
  id_set_mode = protocol.NextId()
  last_set_mode = mode_id
  SendRaw({
    jsonrpc: '2.0', id: id_set_mode, method: 'session/set_mode',
    params: {sessionId: session_id, modeId: mode_id},
  })
enddef

export def ShowConfig()
  if empty(config_opts)
    render.Log('CFG', '当前 agent 未提供配置项')
    return
  endif
  for co in config_opts
    var vals = co->get('options', [])->mapnew((_: number, o: dict<any>) => o->get('value', o->get('name', '?')))
    var ro = co->get('id', '') ==# 'model' ? '（仅展示——无标准切换 RPC）' : ''
    render.Log('CFG', $'{co->get("name", co->get("id", "?"))}: {co->get("currentValue", "?")} {ro}  可选: ' .. vals->join(' | '))
  endfor
enddef

# M4：图片挂载（W4：getfsize<0 显式拒；shellescape；2MB 上限）
export def AttachImage(path: string)
  var full = expand(path)
  if !filereadable(full)
    render.Log('IMG', $'文件不存在：{full}')
    return
  endif
  var size = getfsize(full)
  if size < 0
    render.Log('IMG', $'无法读取文件大小：{full}')
    return
  endif
  if size > 2 * 1024 * 1024
    render.Log('IMG', $'图片超过 2MB 上限（{size} bytes）')
    return
  endif
  var ext = tolower(fnamemodify(full, ':e'))
  var mime = ''
  if ext ==# 'png'
    mime = 'image/png'
  elseif ext ==# 'jpg' || ext ==# 'jpeg'
    mime = 'image/jpeg'
  elseif ext ==# 'webp'
    mime = 'image/webp'
  else
    render.Log('IMG', $'不支持的格式 .{ext}（支持 png/jpg/jpeg/webp）')
    return
  endif
  var b64 = ''
  try
    b64 = substitute(system('base64 < ' .. shellescape(full)), '[\n\r]', '', 'g')
  catch
    render.Log('IMG', 'base64 编码失败（需要 unix base64 命令）')
    return
  endtry
  if v:shell_error != 0 || b64 ==# ''
    render.Log('IMG', 'base64 编码失败')
    return
  endif
  pending_image = {path: full, b64: b64, mime: mime}
  render.Log('IMG', $'附件已挂载：{full}（{size} bytes → {len(b64)} chars）——下次发送携带')
enddef

# 返回发送结果（fix-user-echo 评审 B1）：FirePrompt 据此决定是否回显——
# 发送失败时不能留下一条「没发出去却显示了」的 [你]。失败路径的既有行为不变
def SendRaw(msg: dict<any>): bool
  # 落盘已收口到 protocol.Send（add-context-and-cancel：cancel 走 Send 直发通道，
  # 落盘点必须唯一——否则排障时 cancel 流量缺失）
  if !protocol.Send(msg)
    render.Log('ERR', '发送失败：agent 未运行')
    BusyClear()
    return false
  endif
  return true
enddef
