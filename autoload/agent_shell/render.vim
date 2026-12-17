vim9script
# render.vim — 聊天 buffer 渲染、窗口布局、输入区、busy 指示、折叠与高亮
#
# 设计依据：openspec/changes/add-chat-ui-baseline/design.md（D1-D5）
#  - buffer 结构：[历史区][分隔线][输入区]，input_lnum 锚定分隔线行号
#  - 历史追加插到分隔线之前；输入区常驻尾部；undo 树切断防锚点漂移
#  - busy 画在窗口局部 statusline（零 buffer 残留），timer 仅窗口显示时启动
#  - tool_call 折叠块用自定义 marker «as»,«/as»（防误折叠 vim 内容）
#  - 依赖说明：M1 起 render 顶层 import session（IsBusy 轮询）。
#    session 也 import render —— 形成环，但 vim9script 的 import autoload
#    是符号级惰性加载，实测环内相互调用在 def 编译期可解析（本轮验证）；
#    若后续出问题，回退方案是 NotifyBusyChanged 由 session 直调本模块私有 API

import autoload './session.vim'

const BUFNAME = 'agent-shell-chat'
const SEPARATOR = '── input ──'
const FOLD_OPEN = '«as»'
const FOLD_CLOSE = '«/as»'
const TURN_SEP = '──────'          # 轮次分隔线（visual-hierarchy D3）
const CODE_PREFIX = '│ '           # 围栏代码行的前缀（D6）

# ---------- 日志级别表（visual-hierarchy D2）----------
# 17 种级别 → 归层 → 链接的 Vim 语义高亮组。**跨模块**：DIFF 全在 diff.vim、RPLY 全在
# replay.vim、SESS 一半在 sessions.vim；USE / PLAN / CMD 各有一处是本文件内部不带
# render. 前缀的 Log()。数级别时别只扫 session.vim。
# 它是 syntax 命令的唯一来源：SetupHighlight 的整行 match 与 AI region 的 end 清单
# 都从这里生成——新加一种级别只改这里。
# 不含 TOOL：真实文本是「▸ TOOL …」（RenderToolCall 经 LogLines 直写，不走 Log()），
# 由 NON_LABEL_LINES 单独一条 match 处理。
const LEVELS: dict<string> = {
  ACP: 'Comment',    USE: 'Comment',    CMD: 'Comment',    LOG: 'Comment',
  STEER: 'Special',  QUEUE: 'ModeMsg',  CTX: 'Todo',      IMG: 'ModeMsg',
  MODE: 'ModeMsg',   RPLY: 'ModeMsg',   CFG: 'ModeMsg',   UI: 'ModeMsg',
  PLAN: 'Statement',
  ERR: 'ErrorMsg',   PERM: 'WarningMsg', DIFF: 'WarningMsg', SESS: 'Title',
}

# 「非标签开头」的行——AI region 必须在它们之前断开（D1 end 清单第 2-5 项）。
# 与 LEVELS 紧挨着定义：两者拼起来就是 end 清单的全集。
# **代码行「│ 」不在这里**——它是回答的一部分，走 AI region 的 contains=（D1 例外）。
const NON_LABEL_LINES: list<string> = [
  '[你]', '[你·STEER]', '[STEER]',
  '▸ TOOL', FOLD_CLOSE,
  SEPARATOR, TURN_SEP,
]

var input_lnum = 0          # 分隔线所在行（其下全部是输入区）
var busy_timer = 0          # 0 = 无 timer
var busy_frame_idx = 0
const BUSY_FRAMES = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏']

# ---------- buffer 基础 ----------

def ChatBuf(): number
  if !bufexists(BUFNAME)
    var b = bufadd(BUFNAME)
    bufload(b)
    setbufvar(b, '&buftype', 'nofile')
    setbufvar(b, '&bufhidden', 'hide')
    setbufvar(b, '&swapfile', 0)
    # undo 树切断（design W3）：appendbufline 会进 undo 历史，
    # 用户一次 u 就能把分隔线/输入区卷掉导致锚点失步
    setbufvar(b, '&undolevels', -1)
    # 初始结构：空历史 + 分隔线 + 一行空输入
    appendbufline(b, '$', [SEPARATOR, ''])
    input_lnum = len(getbufline(b, 1, '$')) - 1
  endif
  Reanchor()
  return bufnr(BUFNAME)
enddef

# 按分隔线文本重锚（undo/手改的最后防线，每次 Log 入口调用）
def Reanchor()
  var b = bufnr(BUFNAME)
  if b == -1
    return
  endif
  var lines = getbufline(b, 1, '$')
  var found = 0
  for i in range(len(lines) - 1, 0, -1)  # 从尾找最近一条分隔线
    if lines[i] ==# SEPARATOR
      found = i + 1  # 行号从 1 计
      break
    endif
  endfor
  if found > 0
    input_lnum = found
  else
    EnsureInputArea()
  endif
enddef

# 兜底：分隔线/输入区被删光时重建（返回分隔线行号）
def EnsureInputArea(): number
  var b = bufnr(BUFNAME)
  if b == -1
    call ChatBuf()
    return input_lnum
  endif
  var lines = getbufline(b, 1, '$')
  var has_sep = index(lines, SEPARATOR) >= 0
  if !has_sep
    if len(lines) == 1 && lines[0] ==# ''
      deletebufline(b, 1)
    endif
    appendbufline(b, '$', [SEPARATOR, ''])
    input_lnum = len(getbufline(b, 1, '$')) - 1
  endif
  return input_lnum
enddef

# 历史追加：插到分隔线之前，锚点下移（输入区保持最尾）
def LogLines(rows: list<string>)
  var b = ChatBuf()
  var follow = TailFollowSampled()
  appendbufline(b, input_lnum - 1, rows)
  input_lnum += len(rows)
  if follow
    FollowTail(input_lnum + 1)
  endif
enddef

export def Log(kind: string, text: string)
  LogLines([$'[{kind}] {text}'])
enddef

# ---------- update 渲染（逐类型行为，spec: acp-session + chat-ui） ----------

var did_mark_thought = false
# 流式行状态（2026-11-22 真实 pi 试用暴露：token 级 chunk 逐行渲染碎屏——
# ACP 语义 chunk 应拼接。stream_lnum=0 表示不在流式块中）
var stream_lnum = 0
# toolCallId → 折叠块摘要行号（diff 审查标记定位，design D5）
var tool_blocks: dict<number> = {}
# toolCallId → {title, status, mark}：摘要行结构化重建的真源（避免正则摘放）
var tool_meta: dict<dict<any>> = {}

# 用户消息回显的单一写入器（fix-user-echo design D5）——本地回显与 agent 推回
# 共用，保证两者形态一致。kind: '你' | '你·STEER'
export def EchoUser(kind: string, text: string)
  if text ==# ''
    return  # 显式判空：split("", "\n", true) 得 [''] 不是 []，不判会写出空行
  endif
  EndStream()  # 用户消息插在流式输出中间时先收尾，避免被拼进上一段回答
  did_mark_thought = false
  # 去末尾换行（不去首尾空格）：输入区文本常以换行结尾，不 trim 会多一条空续行
  var body = trim(text, "\r\n", 2)
  # 每行都带前缀（不是只有首行）：聊天 buffer 是按行 append 的扁平文本，
  # 裸续行无法与上一条消息的续行区分
  for raw in split(body, "\n", true)
    var line = substitute(raw, "\r", "", "g")  # 剥 CRLF 的 \r（否则显示成 ^M）
    LogLines(['[' .. kind .. '] ' .. line])
  endfor
enddef

export def Update(upd: any)
  var st = upd->get('sessionUpdate', '')
  if st ==# 'user_message_chunk'
    # 去重（fix-user-echo design D4）：本轮用户消息已本地回显 → agent 的推回
    # 是重复，静默跳过。窗口 = busy && 已回显；轮次未进行（如加载会话的历史
    # 回放）或本轮尚未回显时照常显示。按轮次状态判定，不做文本比对
    if session.IsTurnEchoed()
      return
    endif
    EchoUser('你', upd->get('content', {})->get('text', ''))
  elseif st ==# 'agent_message_chunk'
    StreamChunk(upd->get('content', {})->get('text', ''))
  elseif st ==# 'plan'
    EndStream()
    # visual-hierarchy D5：全部 entries 逐条渲染，每条一行。首行带 [PLAN]，其余行
    # 缩进对齐（6 个空格 = "[PLAN] " 的宽度）。再次收到 plan 是追加，不原地改写旧行
    var entries = upd->get('entries', [])
    if type(entries) == v:t_list && len(entries) > 0
      var rows: list<string> = []
      for i in range(len(entries))
        var e = entries[i]
        if type(e) != v:t_dict
          continue
        endif
        var mark = e->get('status', '') ==# 'completed' ? '✔'
              \ : e->get('status', '') ==# 'in_progress' ? '▶' : '○'
        var row = $'{mark} {e->get("content", "")}'
        add(rows, i == 0 ? '[PLAN] ' .. row : '      ' .. row)
      endfor
      if len(rows) > 0
        LogLines(rows)
      endif
    endif
  elseif st ==# 'tool_call'
    EndStream()
    RenderToolCall(upd)
  elseif st ==# 'tool_call_update'
    RenderToolCallUpdate(upd)
  elseif st ==# 'available_commands_update'
    EndStream()
    var cmds = upd->get('availableCommands', [])
    Log('CMD', $'可用斜杠命令 {len(cmds)} 个：' .. cmds->mapnew((_: number, c: any) => c->get('name', '?'))->join(' '))
  elseif st ==# 'agent_thought_chunk'
    if !did_mark_thought
      Log('AI', '…（思考中）')
      did_mark_thought = true
    endif
  elseif st ==# 'usage_update'
    EndStream()
    Log('USE', CompactUsage(upd))
  else
    # 未知类型静默跳过（spec：前向兼容）
  endif
enddef

# 围栏代码块状态（visual-hierarchy D6）。**跨流式块保留**：EndStream() 不复位它们，
# 只有 EndTurn()（轮次结束 / 会话切换）才清——围栏开着时被 usage / tool_call 打断，
# 之后 agent 发来的闭合围栏才不会被当成开围栏（五审 M1，探针 t/probe_visual3d.vim）。
var in_code = false      # 当前是否在 ``` 围栏内
var code_pend = 0        # 等回填的流式块首行：1 = 这一块的首行带 "[AI] "（前缀要加在它之后）

# 一行定型后判断（D6「回填」）：is_head = 该行是流式块首行（带 "[AI] " 前缀）。
#   ① 剥掉行首 "[AI] " 再判断——agent 的回答常以代码块开头，首行是 "[AI] ```python"
#   ② 以 ``` 开头 → 翻转 in_code，该行不加前缀
#   ③ 否则若 in_code → 加代码前缀（首行加在 "[AI] " 之后，续行加在最前）
def CodeJudge(lnum: number, is_head: bool)
  var b = bufnr(BUFNAME)
  if lnum <= 0
    return
  endif
  var line = getbufline(b, lnum, lnum)[0]
  var body = is_head ? strpart(line, strlen('[AI] ')) : line
  if body =~# '^```'
    in_code = !in_code
    return
  endif
  if !in_code
    return
  endif
  setbufline(b, lnum, is_head ? '[AI] ' .. CODE_PREFIX .. body : CODE_PREFIX .. line)
enddef

# 流式拼接渲染：首 chunk 开块，后续 chunk 拼接到流式行（遇 \n 起新行）
def StreamChunk(text: string)
  if text ==# ''
    return
  endif
  var b = ChatBuf()
  if stream_lnum == 0
    LogLines([$'[AI] '])
    stream_lnum = input_lnum - 1
    code_pend = 1
  endif
  # 行内增长（行数不变）不触发跟随滚动（design D2/W2：判定仅对行数变化事件）
  # 按 \n 分段：末段留在当前行，其余各成一行
  var segs = split(text, "\n", true)
  var cur = getbufline(b, stream_lnum, stream_lnum)[0]
  var grew_rows = false
  for i in range(len(segs))
    if i == 0
      setbufline(b, stream_lnum, cur .. segs[0])
    else
      # 这一行到此结束（后面跟着 \n）——定型，立刻判断围栏 / 回填（D6）。
      # 回填的就是此刻的 stream_lnum 本身：segs[0] 结束时还没自增，segs[i>=1]
      # 自增之后回填的也是 stream_lnum 本身。循环里不要用 -1。
      CodeJudge(stream_lnum, code_pend == 1)
      code_pend = 0
      # fix-session-switch ④：先自增，再插在「上一段所在的行」之后。
      # 此前写成 appendbufline(b, stream_lnum + i - 1, …) 又在下面自增——重复计数，
      # i>=2 时多算一格，续行落到分隔线之下（含 ≥2 个换行的 chunk 第三段起必掉）
      stream_lnum += 1
      input_lnum += 1
      appendbufline(b, stream_lnum - 1, segs[i])
      grew_rows = true
    endif
  endfor
  # 出口一次（design D2：不在循环内逐段调）
  if grew_rows && TailFollowSampled()
    FollowTail(input_lnum + 1)
  endif
enddef

# 视图尾部跟随（design D1-D5，2026-11-29）
# 采样：追加前在目标窗口上下文求值（win_getid 通道——窗口号传 win_execute 是
# 静默 no-op，-es 与 --not-a-term 双环境实测，见 change add-scroll-follow D0）
# 跨语境坑（2026-12-05 用户 vim9script vimrc 实测 E1126）：win_execute 的
# 命令字符串继承调用方脚本语境——vim9 def 内 'let g:...' 直接 E1126。
# 唯一双语境安全通道：setbufvar/getbufvar（buf 变量读写无语句语境依赖）
def TailFollowSampled(): bool
  var b = bufnr(BUFNAME)
  var w = b == -1 ? -1 : bufwinnr(b)
  if w == -1
    return false
  endif
  win_execute(win_getid(w), 'call setbufvar(bufnr(), "as_tail", line("w$") >= line("$") - 1)')
  var res = getbufvar(b, 'as_tail', false)
  setbufvar(b, 'as_tail', '')  # 清理（防串读）
  return res
enddef

# 滚动到 target（行号），光标仲裁（D5）：输入区编辑中则平移回输入区
def FollowTail(target: number)
  var b = bufnr(BUFNAME)
  var w = b == -1 ? -1 : bufwinnr(b)
  if w == -1
    return
  endif
  var wid = win_getid(w)
  win_execute(wid, 'call setbufvar(bufnr(), "as_dot", line("."))')
  var dot = getbufvar(b, 'as_dot', 0)
  setbufvar(b, 'as_dot', 0)
  win_execute(wid, $'normal! {target}G')
  if dot > input_lnum
    # 光标在输入区：平移回输入区（行数已 +，原相对位置恢复）
    win_execute(wid, $'normal! {dot}G')
  endif
enddef

# 流式块收尾（其他消息类型到达 / 会话切换 / 轮次结束时调用；幂等）。
# visual-hierarchy D6：只收流式块，**不复位围栏状态**——in_code 跨块保留，打断后
# agent 继续输出的闭合围栏才认得出来。轮次中间的 7 处调用（EchoUser / plan /
# tool_call / commands / usage / 回放抑制 / Separator）都走这里。
export def EndStream()
  if stream_lnum != 0
    # 末行悬空：回答不以 \n 结尾时，围栏内的最后一行永远等不到「下一个 chunk 带来
    # 换行」去回填——这里补一次。只改那一行，不动 in_code
    if in_code
      CodeJudge(stream_lnum, code_pend == 1)
    endif
    stream_lnum = 0
  endif
  code_pend = 0
enddef

# 轮次结束 / 会话切换的收尾（五审 M1）：EndStream + 复位围栏状态。
# 只在 session.vim 的 BusyClear() 与 ResetSessionState() 两处调用。
export def EndTurn()
  EndStream()
  in_code = false
enddef

# 轮次分隔线（visual-hierarchy D3）：先收流式块再写线——不依赖「stopReason 之前
# 一定有 usage_update 触发过 EndStream」（取消路径就不发 usage、流式块还开着）。
# 调在 BusyClear() 之前；围栏状态随后由 BusyClear() → EndTurn() 清。
export def Separator()
  EndStream()
  LogLines([TURN_SEP])
enddef

# 测试入口：级别表全集（visual_every_level_colored / visual_level_then_ai_no_leak 遍历用）
export def LevelNames(): list<string>
  return sort(keys(LEVELS))
enddef

# 测试入口：AI region 的 end 清单全集 = 级别表 + 非标签行
export def BoundaryLines(): list<string>
  var out: list<string> = []
  for k in sort(keys(LEVELS))
    add(out, '[' .. k .. ']')
  endfor
  return out + NON_LABEL_LINES
enddef

# ---------- [CTX] 待发上下文区（add-context-and-cancel design D6） ----------
# 可变区（非追加式历史）：每次列表变化原地重绘。锚不存行号——重绘时按标题
# 文本全 buffer 扫描重定位（评审 N1 防漂移：历史增长不顶它走，但按文本找最稳）
const CTX_TITLE = '[CTX] 待发上下文'

# 返回待发区首行行号（无块返回 0）
def CtxBlockLnum(): number
  var b = bufnr(BUFNAME)
  if b == -1
    return 0
  endif
  var lines = getbufline(b, 1, '$')
  var idx = match(lines, '^' .. escape(CTX_TITLE, '[') .. ' ')
  return idx == -1 ? 0 : idx + 1
enddef

# 待发区共占行数（标题 + N 条目）；无块 0
def CtxBlockHeight(): number
  var start = CtxBlockLnum()
  if start == 0
    return 0
  endif
  var b = bufnr(BUFNAME)
  var lines = getbufline(b, start + 1, '$')
  var n = 0
  for l in lines
    if l !~# '^\[CTX\]   \d\+\. '
      break
    endif
    n += 1
  endfor
  return 1 + n
enddef

# 列表变化时调用（session.AddContext/Remove/Clear/Commit/Reset → 此处）
export def ContextChanged()
  var b = ChatBuf()
  var items = session.PendingContext()
  var start = CtxBlockLnum()
  var old_h = CtxBlockHeight()
  var rows: list<string> = []
  if !empty(items)
    add(rows, $'{CTX_TITLE} {len(items)} 项（随下次发送携带，:AgentContextRemove N 移除）:')
    for i in range(len(items))
      var c = items[i]
      var size = strlen(c->get('text', ''))
      add(rows, $'[CTX]   {i + 1}. {c["label"]}（{c->get("kind", "?")}，{size} bytes）')
    endfor
  endif
  # 重绘前采样跟随（与 LogLines 同语义——视区在尾部才跟随）
  var follow = TailFollowSampled()
  if start > 0
    # 原地替换：先删旧块再在原位插新行（保持它在历史中的位置）
    var at = start
    if old_h > 0
      deletebufline(b, start, start + old_h - 1)
      input_lnum -= old_h
    endif
    if !empty(rows)
      appendbufline(b, at - 1, rows)
      input_lnum += len(rows)
    endif
    # 同步另外两个行号锚（fix-busy-and-ctx-anchors design D2）：render.vim 有三个
    # 行号锚——input_lnum（分隔线）、stream_lnum（流式块）、tool_blocks（各工具块
    # 摘要行）。上面只调了 input_lnum；待发区在流式块 / 工具块**上方**变高变矮时，
    # 它们整体平移，后两个锚必须跟着动，否则：
    #   - 流式块：后续 chunk 追加到错误的行（变矮时直接写到分隔线上）
    #   - 工具块：tool_call_update 按旧行号 setbufline，**覆盖**别的行（实测把一条
    #     附件条目改写成了 TOOL 摘要，真工具块仍停在 pending）
    # 条件「锚在旧块末行之下」：下方的块才受影响；待发区下方的插入不移动已有的块
    var delta = len(rows) - old_h
    if stream_lnum > 0 && stream_lnum >= start + old_h
      stream_lnum += delta
    endif
    for [tid, tlnum] in items(tool_blocks)
      if tlnum >= start + old_h
        tool_blocks[tid] = tlnum + delta
      endif
    endfor
  elseif !empty(rows)
    # 新块：经 LogLines 插到分隔线上方
    LogLines(rows)
    return  # LogLines 已处理跟随
  else
    return  # 无块且无内容——无事
  endif
  if follow
    FollowTail(input_lnum + 1)
  endif
enddef

# tool_call 折叠块（design D3）：
#   ▸ TOOL title: status «as»1
#     <content>
#   «/as»
def RenderToolCall(upd: dict<any>)
  var title = upd->get('title', '')
  var status = upd->get('status', '')
  var content = ''
  var c = upd->get('content', {})
  if type(c) == v:t_dict
    content = c->get('text', '')
  endif
  var rows: list<string> = [$'▸ TOOL {title}: {status} {FOLD_OPEN}1']
  if content !=# ''
    for line in split(content, "\n")
      add(rows, '  ' .. line)
    endfor
  endif
  add(rows, FOLD_CLOSE)
  LogLines(rows)
  # 记录摘要行锚（LogLines 后行号=插入区首行-1-其余行……直接取：插入后摘要行=input_lnum-len(rows)）
  var id = upd->get('toolCallId', '')
  if id !=# ''
    tool_blocks[id] = input_lnum - len(rows)
    tool_meta[id] = {title: title, status: status, mark: ''}
  endif
enddef

# tool_call_update 渲染（M1 遗留修正）：title 演进/状态更新；diff content 追加展示
def RenderToolCallUpdate(upd: dict<any>)
  var id = upd->get('toolCallId', '')
  var lnum = get(tool_blocks, id, 0)
  var meta = get(tool_meta, id, {})
  if lnum == 0 || empty(meta)
    return  # 对应块未渲染——静默
  endif
  # 合并演进字段（title/status 更新；mark 保留既有）
  var t = upd->get('title', '')
  if t !=# ''
    meta['title'] = t
  endif
  var st = upd->get('status', '')
  if st !=# ''
    meta['status'] = st
  endif
  tool_meta[id] = meta
  # 结构化重建摘要行（验证报告 W-1 连带修复：正则摘放标记的路径全部废除）
  var b = bufnr(BUFNAME)
  setbufline(b, lnum, $'▸ TOOL {meta["title"]}: {meta["status"]}{meta["mark"]} {FOLD_OPEN}1')
enddef

def CompactUsage(upd: dict<any>): string
  var u = upd->get('usage', upd)
  var parts: list<string> = []
  for [label, key] in [['in', 'inputTokens'], ['out', 'outputTokens'], ['ctx', 'contextWindow']]
    if u->has_key(key)
      add(parts, $'{label}={u[key]}')
    endif
  endfor
  return empty(parts) ? '(usage)' : parts->join(' ')
enddef

# M5 steering 输入区入口（<M-CR> 映射转发；提取逻辑与 SendInput 一致）
export def SteerInput()
  var b = ChatBuf()
  var lines = getbufline(b, input_lnum + 1, '$')
  var start = 0
  while start < len(lines) && lines[start] =~# '^\s*$'
    start += 1
  endwhile
  var last = len(lines) - 1
  while last >= start && lines[last] =~# '^\s*$'
    last -= 1
  endwhile
  if last < start
    # 空输入但可能有挂起图片——交给 SteerText 判定（组包含图）
    session.SteerText('')
    return
  endif
  var text = join(lines[start : last], "\n")
  if text =~# '^\['
    echom '输入以 [ 开头（历史区防线），整条拒绝'
    return
  endif
  session.SteerText(text)
  deletebufline(b, input_lnum + 1, '$')
  appendbufline(b, '$', '')
enddef

# diff 审查标记（design D5）：state ∈ reviewing|accepted|rejected|pending
export def MarkToolCall(id: string, state: string)
  var b = bufnr(BUFNAME)
  var lnum = get(tool_blocks, id, 0)
  var meta = get(tool_meta, id, {})
  if lnum == 0 || empty(meta)
    return
  endif
  var mark = state ==# 'accepted' ? ' ✓' : state ==# 'rejected' ? ' ✗' : state ==# 'reviewing' ? '（审查中）' : '（待审查）'
  meta['mark'] = mark
  tool_meta[id] = meta
  setbufline(b, lnum, $'▸ TOOL {meta["title"]}: {meta["status"]}{meta["mark"]} {FOLD_OPEN}1')
enddef

# ---------- 输入区发送（export：映射与测试共用入口，design W7） ----------

export def SendInput()
  var b = ChatBuf()
  var lines = getbufline(b, input_lnum + 1, '$')
  # 保序 join：仅去首尾空白行，中间空行保留（spec：粘贴多行不失真）
  var start = 0
  while start < len(lines) && lines[start] =~# '^\s*$'
    start += 1
  endwhile
  var last = len(lines) - 1
  while last >= start && lines[last] =~# '^\s*$'
    last -= 1
  endwhile
  if last < start
    # B4：空输入但有挂起图片 → 放行（仅 image block 由 session 组包）
    # add-context-and-cancel：放行条件扩为「图片或待发上下文」（附件-only 是合法 prompt）
    if empty(session.PendingImage()) && empty(session.PendingContext())
      echom '输入区为空'
      return
    endif
    session.SendPromptText('')
    # 清空输入区（保持一行）
    deletebufline(b, input_lnum + 1, '$')
    appendbufline(b, '$', '')
    return
  endif
  var text = join(lines[start : last], "\n")
  if text =~# '^\['
    echom '输入以 [ 开头（历史区防线），整条拒绝'
    return
  endif
  did_mark_thought = false
  session.SendPromptText(text)
  # 清空输入区（保留一行空行）
  deletebufline(b, input_lnum + 1, '$')
  appendbufline(b, '$', '')
  var w = bufwinnr(b)
  if w != -1
    win_execute(win_getid(w), $'normal! {input_lnum + 1}G')
  endif
enddef

# ---------- 窗口布局（design D5） ----------

def LayoutOf(arg: string): string
  if arg ==# 'right' || arg ==# 'bottom'
    return arg
  endif
  if exists('g:agent_shell_layout') && (g:agent_shell_layout ==# 'right' || g:agent_shell_layout ==# 'bottom')
    return g:agent_shell_layout
  endif
  return 'bottom'
enddef

export def Open(layout_arg: string = '')
  var layout = LayoutOf(layout_arg)
  var b = ChatBuf()
  var win = bufwinnr(b)
  if win == -1
    # headless（-es）下 split 静默失败：bufwinnr 仍 -1，窗口分支自然跳过
    if layout ==# 'right'
      var w = exists('g:agent_shell_right_width') ? g:agent_shell_right_width : 46
      # vim9 def 内 execute 'Nsplit' 的数字前缀会被当 range（E1050），
      # 必须先 split 再 resize 两步（实证）
      execute 'rightbelow vsplit'
      execute $'vertical resize {w}'
    else
      var h = exists('g:agent_shell_bottom_height') ? g:agent_shell_bottom_height : 12
      execute 'rightbelow split'
      execute $'resize {h}'
    endif
    execute $'buffer {b}'
    win = bufwinnr(b)
  endif
  if win != -1
    SetupWindow(win)
    win_execute(win_getid(win), $'normal! {input_lnum + 1}G')
  endif
enddef

# win_execute 参数是 window-ID：调用方一律传 win_getid(w)（窗口号传参在
# -es 与 --not-a-term 双环境实测均静默 no-op——add-scroll-follow D0 连带修复）
def SetupWindow(win: number)
  var wid = win_getid(win)
  win_execute(wid, 'setlocal foldmethod=marker')
  win_execute(wid, $'setlocal foldmarker={FOLD_OPEN},{FOLD_CLOSE}')
  win_execute(wid, 'setlocal foldlevel=1')
  win_execute(wid, 'setlocal statusline=%{agent_shell#render#StatusLine()}')
  # buffer-local 按键：normal+insert 的 <CR>（design W5），y/n 权限
  win_execute(wid, 'nnoremap <buffer> <CR> <ScriptCmd>agent_shell#render#SendInput()<CR>')
  win_execute(wid, 'inoremap <buffer> <CR> <ScriptCmd>agent_shell#render#SendInput()<CR>')
  win_execute(wid, 'nnoremap <buffer> y <ScriptCmd>agent_shell#session#PermAllow()<CR>')
  win_execute(wid, 'nnoremap <buffer> n <ScriptCmd>agent_shell#session#PermReject()<CR>')
  win_execute(wid, 'nnoremap <buffer> d <ScriptCmd>agent_shell#diff#Review()<CR>')
  # M4 补全：completefunc（buffer-local，# 全局名）+ Tab 映射（W5 逃生口）
  win_execute(wid, 'setlocal completefunc=agent_shell#complete#Input')
  if !exists('g:agent_shell_no_tab_map') || !g:agent_shell_no_tab_map
    win_execute(wid, 'inoremap <buffer> <Tab> <ScriptCmd>agent_shell#complete#Tab()<CR>')
  endif
  # M5 steering：<M-CR>（normal + insert；终端兼容见 README 附录）
  win_execute(wid, 'nnoremap <buffer> <M-CR> <ScriptCmd>agent_shell#render#SteerInput()<CR>')
  win_execute(wid, 'inoremap <buffer> <M-CR> <ScriptCmd>agent_shell#render#SteerInput()<CR>')
  # 轮次取消：仅 normal 态 <C-c>（design D10）——insert 态不映射（那是用户中断
  # 输入的习惯键）；inputlist 等交互 API 期间 <C-c> 走 Vim 原生中断，不受映射影响
  win_execute(wid, 'nnoremap <buffer> <C-c> <ScriptCmd>agent_shell#session#Cancel()<CR>')
  # visual-hierarchy D4：折叠标记 conceal。与 g:agent_shell_highlight 同进同退——
  # conceallevel=2 对窗口内所有带 conceal 的语法生效，不只对本插件的；关掉高亮
  # = 用户明确说「别动显示」，那就连 conceal 一起别动（扫地僧四审 Q4）。
  # 关掉时显式清回 0：窗口可能是上一轮开着高亮时留下的
  if !exists('g:agent_shell_highlight') || g:agent_shell_highlight
    win_execute(wid, 'setlocal conceallevel=2 concealcursor=n')
  else
    win_execute(wid, 'setlocal conceallevel=0')
  endif
  SetupHighlight(win)
enddef

# ---------- 高亮（design D4 → visual-hierarchy D1/D2/D4）----------

# 把正则里的特殊字符转义（级别名、分隔线里的「─」「▸」是字面字符，「[」「/」要转义）
def ReEsc(s: string): string
  return escape(s, '^$.*[]~/\')
enddef

# AI region 的 end 模式：由 LEVELS + NON_LABEL_LINES 拼出，不手写。
# 每个成员是「行首紧跟它」(\ze 零宽断言在行首)——region 在那一行之前结束。
def AiEndPattern(): string
  var parts: list<string> = []
  for k in sort(keys(LEVELS))
    add(parts, $'^\ze\[{k}\]')
  endfor
  for l in NON_LABEL_LINES
    add(parts, $'^\ze{ReEsc(l)}')
  endfor
  return parts->join('\|')
enddef

# 清掉本插件在窗口里的全部语法项（按名逐个清——见 SetupHighlight 的说明）
def ClearOwnSyntax(wid: number)
  # win_execute 只能执行命令、不返回输出 → 经 buf 变量回读
  win_execute(wid, 'call setbufvar(bufnr(), "as_synlist", execute("silent syntax list"))')
  var names: list<string> = []
  for l in split(getbufvar(bufnr(BUFNAME), 'as_synlist', ''), "\n")
    var n = matchstr(l, '^AgentShell\w*')
    if n !=# ''
      add(names, n)
    endif
  endfor
  setbufvar(bufnr(BUFNAME), 'as_synlist', '')
  for n in names
    win_execute(wid, $'syntax clear {n}')
  endfor
enddef

def SetupHighlight(win: number)
  if win == -1
    return  # 无窗口时跳过（syntax 需窗口上下文）
  endif
  var wid = win_getid(win)
  # 必须先清：match 与 region 同名不互相替换、会并存——本组 AgentShellAI 从 match 改成了
  # region，插件重载 / 不重启 Vim 就 :AgentOpen 时旧 match 已在窗口里。
  # g:agent_shell_highlight = 0 时也要清：窗口里可能留着上一轮开着高亮时的定义。
  # **`syntax clear AgentShell*` 是无效写法**（实现期实测，三轮评审都没抓到）：带通配符时
  # Vim 把它当高亮组名找（:h :syn-clear——syntax clear {group} 清的是链接到该组的项），
  # 我们的项链接到 String / Comment 等通用组，于是报 E28、一项都不清。
  # 有效写法：从 syntax list 取出全部 AgentShell* 项名，逐个按名清（实测 25 → 0）
  ClearOwnSyntax(wid)
  if exists('g:agent_shell_highlight') && !g:agent_shell_highlight
    return
  endif
  # ① 各级别整行 match（.* 吃到行尾）+ 非标签行
  for k in sort(keys(LEVELS))
    win_execute(wid, $'syntax match AgentShell{k} "^\[{k}\].*"')
  endfor
  # [你·STEER] 是 EchoUser 直写的转向回显（不走 Log()）；[STEER] 本身是级别表里的 STEER
  win_execute(wid, 'syntax match AgentShellYou "^\[你\].*\|^\[你·STEER\].*"')
  # AgentShellTOOL 必须 contains=AgentShellFold：它的 match 从行首吃到行尾，会把摘要行
  # 末尾的 «as» 一并抢走——Fold 定义在后也赢不了（实测读到 AgentShellTOOL）
  win_execute(wid, $'syntax match AgentShellTOOL "^▸ TOOL.*" contains=AgentShellFold')
  win_execute(wid, $'syntax match AgentShellSep "^{ReEsc(SEPARATOR)}$"')
  win_execute(wid, $'syntax match AgentShellTurnSep "^{ReEsc(TURN_SEP)}$"')
  # ② AI region：start 排除思考行（\@! 负向断言——不靠定义顺序），end 从级别表生成，
  #    contains= 代码行 + 思考行。思考行 [AI] …（思考中）与回答首行同以 [AI] 开头，且
  #    真实到达顺序下它落在上一个 region 的内部（思考行插在回答中间）——region 的优先级
  #    高于 match，思考行不在 contains= 里会被整段回答色盖住（实现期实测）
  win_execute(wid, $'syntax region AgentShellAI start=/^\[AI\]\%( …（思考中）\)\@!/ end=/{AiEndPattern()}/ contains=AgentShellCode,AgentShellThink')
  # ③ 思考行 match（contained：只在 AI region 内生效——它永远在回答中间或紧邻回答）
  win_execute(wid, 'syntax match AgentShellThink contained "^\[AI\] …（思考中）.*"')
  # ④ 代码行两种形态：首行（[AI] + 前缀 + 正文）与续行（前缀在最前），contained 在 AI 里
  win_execute(wid, 'syntax match AgentShellCode contained "^\[AI\] │ .*\|^│ .*"')
  # 折叠标记 conceal（D4）
  win_execute(wid, $'syntax match AgentShellFold "{FOLD_OPEN}\|{FOLD_CLOSE}" conceal')
  # 从头同步：聊天 buffer 是追加式的小 buffer，默认的「从光标倒找同步点」在 -es / 无视区时
  # 读不到后面区域的高亮（synID 返回 0）。fromstart 让每一行立即按最新 syntax 着色
  win_execute(wid, 'syntax sync fromstart')
  # 颜色来源按 g:agent_shell_colors 分派（builtin-colors design D1）：
  # 先 Reset（两步：clear 把旧形态打掉——对粘性组它还原成 v0.7.0 的 default link、不是 cleared；
  # NONE 连底色一起压——升级用户的 AgentShellCode 带底色，只压前景会残留），再建当前档的形态。
  # 不用 highlight default link：default 对已有色值的组是 no-op，切档会残留（design D3）
  ResetHlGroups()
  var mode = ColorsMode()
  if mode ==# 'builtin'
    ApplyBuiltinColors()
  elseif mode ==# 'theme'
    ApplyThemeColors()
  endif
enddef

# ---------- 配色来源（builtin-colors） ----------

# 本插件全部高亮组：级别表 + 非级别组。Reset / 三档函数都遍历它
def HlGroupNames(): list<string>
  var names: list<string> = []
  for k in sort(keys(LEVELS))
    add(names, 'AgentShell' .. k)
  endfor
  return names + ['AgentShellYou', 'AgentShellTOOL', 'AgentShellSep', 'AgentShellTurnSep',
        \ 'AgentShellAI', 'AgentShellThink', 'AgentShellCode', 'AgentShellFold']
enddef

# 两步 Reset（design D1）：两步各管一半，缺任一步都有一种形态漏网。
#   • 单 clear：对粘性组（曾被 highlight default link 建过）无条件还原成那个 default link
#   • 单 NONE：对「粘性 + 带底色的 direct」底色残留
#   • highlight X NONE 单用：对粘性组无效（还原成 default link）
# 不加 highlight link X NONE——会让之后的 default link 永久失效（给后来者埋雷）
def ResetHlGroups()
  for g in HlGroupNames()
    execute $'highlight clear {g}'
    execute $'highlight {g} ctermfg=NONE guifg=NONE ctermbg=NONE guibg=NONE'
  endfor
enddef

# 内置配色（design D2）：按 &background 分深 / 浅两套；direct、不带 default。
# 色值是默认值不是规范——spec 只约束「重要层 / 用户 / 回答 / 工具两两不同色」
def ApplyBuiltinColors()
  var dark = &background ==# 'dark'
  # 组名 → [深色 guifg, 深色 ctermfg, 浅色 guifg, 浅色 ctermfg]
  #
  # 四主色（You / TOOL / PERM / AI）受 spec「内置配色的可辨识度」约束：两两颜色距离
  # （色相距离 + 明度距离 × 150）≥ 40，真彩与 256 色、深 / 浅都要过——t/test_visual.vim 的
  # colors_palette_contrast_* 在运行时算，改任何一个主角色的色号先跑它们（浅色真彩的余量只有 2.5）。
  # 四个角色各占一个色相象限：You 青、TOOL 绿、PERM 红（+粗）、AI 中性。
  # 带语义约束的穷举搜索选出来的，不是手挑——手挑两次都把撞色挪了个地方：
  #   · TOOL 不能用紫：与 SESS（会话切换，淡紫）距离只有 12
  #   · PERM 不能用金黄：与 AI（米白）同一色相（v0.8.0 的撞法）
  #   · 浅色下 PERM 只有砖红过对比度：洋红 / 玫红在浅底上 < 4.5:1
  var table: dict<list<any>> = {
    You:       ['#8fbcbb', 109, '#1f7a80', 30],
    AI:        ['#e0d6c3', 254, '#3f3830', 237],
    Think:     ['#908caa', 103, '#6f6690', 60],
    TOOL:      ['#95b860', 107, '#5a7a30', 65],
    Fold:      ['#524f67', 240, '#b0adbb', 250],
    ERR:       ['#eb6f92', 204, '#b3261e', 124],
    PERM:      ['#eb6f92', 204, '#a04a2a', 130],
    DIFF:      ['#ebbcba', 217, '#8c3a52', 131],
    SESS:      ['#c4a7e7', 183, '#6a3d9a', 55],
    PLAN:      ['#7ba7d6', 110, '#2a5fa8', 25],
    TurnSep:   ['#403e52', 238, '#c8c5d0', 252],
    Sep:       ['#403e52', 238, '#c8c5d0', 252],
  }
  # 普通层共用一套；噪音层共用一套——与表同格式（4 元素：深 guifg / 深 ctermfg / 浅 guifg / 浅 ctermfg）
  var normal: list<any> = ['#8ebaa6', 108, '#3d6b5c', 23]
  var noise: list<any> = ['#6e6a86', 244, '#8a8896', 248]
  var codebg = dark ? ['#2a283e', 236] : ['#eae4d8', 254]
  for k in ['STEER', 'QUEUE', 'CTX', 'IMG', 'MODE', 'RPLY', 'CFG', 'UI']
    table[k] = normal
  endfor
  for k in ['ACP', 'USE', 'CMD', 'LOG']
    table[k] = noise
  endfor
  for [k, c] in items(table)
    if dark
      execute $'highlight AgentShell{k} guifg={c[0]} ctermfg={c[1]}'
    else
      execute $'highlight AgentShell{k} guifg={c[2]} ctermfg={c[3]}'
    endif
  endfor
  # PERM 加粗（深浅都加）：权限是唯一需要用户立刻动手的行。深色下与 ERR 同为红（语义上都是
  # 「必须停下看」），靠粗细 + [PERM] / [ERR] 标签区分。cterm= 与 gui= 两个都写——tgc 关时 Vim
  # 用 cterm=、开时用 gui=，只写一个在另一种终端模式下读不到粗体。
  # bold 只在 clear / :colorscheme 整个清掉组时才消失（只改色不会去掉它）——所以这行必须在
  # 上面的循环之后；ResetHlGroups 的两步（clear + NONE）会把它一并清掉，切档不残留。
  execute 'highlight AgentShellPERM cterm=bold gui=bold'
  # Code：回答色 + 底色
  var ai = table.AI
  if dark
    execute $'highlight AgentShellCode guifg={ai[0]} ctermfg={ai[1]} guibg={codebg[0]} ctermbg={codebg[1]}'
  else
    execute $'highlight AgentShellCode guifg={ai[2]} ctermfg={ai[3]} guibg={codebg[0]} ctermbg={codebg[1]}'
  endif
enddef

# 跟随主题（design D1）：非 default 的 link——default 对已有色值的组是 no-op
def ApplyThemeColors()
  for [k, grp] in items(LEVELS)
    execute $'highlight link AgentShell{k} {grp}'
  endfor
  execute 'highlight link AgentShellYou Identifier'
  execute 'highlight link AgentShellTOOL Special'
  execute 'highlight link AgentShellSep NonText'
  execute 'highlight link AgentShellTurnSep NonText'
  execute 'highlight link AgentShellAI String'
  execute 'highlight link AgentShellThink Comment'
  execute 'highlight link AgentShellCode CursorLine'
  execute 'highlight link AgentShellFold NonText'
enddef

# 档位（design D4）：先判类型——vim9 下对 Number / Float / List / Dict 做 !=# 抛 E1072。
# g:agent_shell_colors = 0（把开关当布尔用）是最常见的误用，必须不报错
def ColorsMode(): string
  var v = get(g:, 'agent_shell_colors', 'builtin')
  if type(v) == v:t_string && index(['builtin', 'theme', 'none'], v) >= 0
    return v
  endif
  WarnInvalid(v)
  return 'builtin'
enddef

var last_invalid = ''

# 每个非法值提示一次（以 string(v) 为键）
def WarnInvalid(v: any)
  var key = string(v)
  if key ==# last_invalid
    return
  endif
  last_invalid = key
  Log('UI', $'g:agent_shell_colors 的取值 {key} 无效（可选 builtin / theme / none），按 builtin 处理')
enddef

# :colorscheme 之后三档都重做（design D3）：它对高亮组是破坏性的——direct 被清、
# 非 default link 被清、带粘性位的组被还原成 v0.7.0 的 default link。
# 此时不必 Reset：组要么 cleared、要么 default link，link / direct 都直接生效。
# 'theme' 档不能早返回（B1）：非 default link 在 :colorscheme 后是 cleared，不重做就全无色
export def OnColorScheme()
  if exists('g:agent_shell_highlight') && !g:agent_shell_highlight
    return
  endif
  # win_findbuf 跨标签页可见；bufwinnr 只看当前标签页
  if len(win_findbuf(bufnr(BUFNAME))) == 0
    return
  endif
  var mode = ColorsMode()
  if mode ==# 'builtin'
    ApplyBuiltinColors()
  elseif mode ==# 'theme'
    ApplyThemeColors()
  else
    ResetHlGroups()
  endif
enddef

# ---------- busy（design D2；状态由 session 持有） ----------

# statusline 表达式入口（export 注册 # 全局名供 %{...} 引用）
export def StatusLine(): string
  # defer-switch-until-idle design D7：待切换的标记**两个分支都画**——它只能在忙时
  # 登记，整个等待期间都走 busy 分支；只在空闲时画等于等待全程不可见
  var defer = session.HasDeferredSwitch() ? ' ⏳' : ''
  if session.IsBusy()
    return BUSY_FRAMES[busy_frame_idx % len(BUSY_FRAMES)] .. ' agent working…' .. session.UsageBrief() .. defer
  endif
  return 'agent-shell' .. session.UsageBrief() .. defer
enddef

# session 在轮次起止时调用
export def NotifyBusyChanged()
  var b = bufnr(BUFNAME)
  if b == -1
    return
  endif
  if session.IsBusy()
    # 先判窗口在不在，再分「起表 / 重画」（defer-switch-until-idle design D7）：
    # 登记待切换时 timer 已在跑，⏳ 不重画要等下一帧（≤120ms）。不能直接加 else——
    # 会误伤「忙但窗口没显示」（bufwinnr == -1，headless 就是）
    var w = bufwinnr(b)
    if w != -1
      if busy_timer == 0
        busy_timer = timer_start(120, (t: number) => Tick(t), {repeat: -1})
      else
        win_execute(win_getid(w), 'redrawstatus')  # 与 BusyTeardown / Tick 同一写法
      endif
    endif
  else
    BusyTeardown()
  endif
enddef

def BusyTeardown()
  if busy_timer != 0
    timer_stop(busy_timer)
    busy_timer = 0
  endif
  var b = bufnr(BUFNAME)
  var w = b == -1 ? -1 : bufwinnr(b)
  if w != -1
    win_execute(win_getid(w), 'redrawstatus')
  endif
enddef

# timer tick：自检自灭（design W2）
def Tick(_: number)
  var b = bufnr(BUFNAME)
  if !session.IsBusy() || bufwinnr(b) == -1
    BusyTeardown()
    return
  endif
  busy_frame_idx += 1
  var w = bufwinnr(b)
  if w != -1
    win_execute(win_getid(w), 'redrawstatus')
  endif
enddef

# 测试断言入口：当前帧字符
export def BusyFrame(): string
  return BUSY_FRAMES[busy_frame_idx % len(BUSY_FRAMES)]
enddef

