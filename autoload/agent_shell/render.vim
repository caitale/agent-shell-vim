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
    var first = upd->get('entries', [])->get(0, {})
    Log('PLAN', $'{first->get("content", "")} ({first->get("status", "")})')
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

# 流式拼接渲染：首 chunk 开块，后续 chunk 拼接到流式行（遇 \n 起新行）
def StreamChunk(text: string)
  if text ==# ''
    return
  endif
  var b = ChatBuf()
  if stream_lnum == 0
    LogLines([$'[AI] '])
    stream_lnum = input_lnum - 1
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

# 流式块收尾（轮次结束/其他消息类型到达/会话切换时调用；幂等）
export def EndStream()
  stream_lnum = 0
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
  win_execute(wid, 'nnoremap <buffer> y <ScriptCmd>agent_shell#session#PermAnswer(''allow_once'')<CR>')
  win_execute(wid, 'nnoremap <buffer> n <ScriptCmd>agent_shell#session#PermAnswer(''reject_once'')<CR>')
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
  SetupHighlight(win)
enddef

# ---------- 高亮（design D4） ----------

def SetupHighlight(win: number)
  if exists('g:agent_shell_highlight') && !g:agent_shell_highlight
    return
  endif
  if win == -1
    return  # 无窗口时跳过（syntax 需窗口上下文）
  endif
  var hl: list<string> = [
    'You  Identifier', 'Steer Special', 'AI   String', 'TOOL Special', 'PLAN Statement',
    'PERM WarningMsg', 'ERR  ErrorMsg', 'USE  Comment', 'CMD  Comment',
    'ACP  Comment', 'Sep  NonText', 'LOG  Comment', 'CTX  Todo',
  ]
  win_execute(win_getid(win), [
    'syntax match AgentShellYou  "^\[你]"',
    'syntax match AgentShellSteer "^\[你·STEER\]\|^\[STEER\]"',
    'syntax match AgentShellAI   "^\[AI]"',
    'syntax match AgentShellTOOL "^\[TOOL]"',
    'syntax match AgentShellPLAN "^\[PLAN]"',
    'syntax match AgentShellPERM "^\[PERM]"',
    'syntax match AgentShellERR  "^\[ERR]"',
    'syntax match AgentShellLOG  "^\[LOG]"',
    'syntax match AgentShellUSE  "^\[USE]"',
    'syntax match AgentShellCMD  "^\[CMD]"',
    'syntax match AgentShellACP  "^\[ACP]"',
    'syntax match AgentShellCTX  "^\[CTX]"',
    $'syntax match AgentShellSep  "^{SEPARATOR}"',
  ])
  for h in hl
    execute 'highlight default link AgentShell' .. h
  endfor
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

