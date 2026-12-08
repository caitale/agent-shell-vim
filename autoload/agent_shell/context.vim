vim9script
# context.vim — 上下文注入采集（add-context-and-cancel design D4/D7/D8）
#
# 纯数据采集模块：把「文件 / 选区 / 诊断」整理成待发上下文 dict。
# Collect* 函数自身不依赖 session（纯函数，可单测）；文件底部的命令层入口
# import session 做 AddContext 衔接——依赖方向单一（context → session），
# 不与 render↔session 既有环叠加。
#
# 采集函数的「当前 buffer / 光标行 / 选区标记」均依赖**调用时的编辑窗口上下文**：
# 命令定义用 <cmd> 映射形态（或命令行直接敲），不要在聊天窗里 :call 这些函数。
#
# 返回形状：{kind, uri, mime, text, label}
#   kind: file | selection | diag
# 失败返回 {}，并由 err() 给出原因（echom，不进聊天历史）

import autoload './session.vim'

const MAX_BYTES_DEFAULT = 256 * 1024

def MaxBytes(): number
  return exists('g:agent_shell_context_max_bytes') ? g:agent_shell_context_max_bytes : MAX_BYTES_DEFAULT
enddef

# 按扩展名推 MIME（最小映射，未知给 text/plain）
def MimeOf(path: string): string
  var ext = tolower(fnamemodify(path, ':e'))
  var known: dict<string> = {
    vim: 'text/x-vim', py: 'text/x-python', go: 'text/x-go', js: 'text/javascript',
    ts: 'text/typescript', jsx: 'text/javascript', tsx: 'text/typescript',
    json: 'application/json', md: 'text/markdown', yaml: 'text/yaml', yml: 'text/yaml',
    sh: 'text/x-sh', zsh: 'text/x-zsh', c: 'text/x-c', h: 'text/x-c', cpp: 'text/x-c++',
    rs: 'text/x-rust', java: 'text/x-java', rb: 'text/x-ruby', lua: 'text/x-lua',
    html: 'text/html', css: 'text/css', sql: 'text/x-sql', toml: 'text/toml',
  }
  return get(known, ext, 'text/plain')
enddef

# 文本超限截断（design D4）：截到上限并标注原始大小
def ClampText(text: string): string
  var max = MaxBytes()
  if strlen(text) <= max
    return text
  endif
  return strpart(text, 0, max) .. $'\n…（已截断，原 {strlen(text)} bytes）'
enddef

def Err(msg: string)
  echohl WarningMsg
  echom $'[agent-shell] {msg}'
  echohl None
enddef

# 文件：path 为空取当前 buffer（须是文件类型 buffer）
export def CollectFile(path: string): dict<any>
  var buf = bufnr('%')
  var full = ''
  var text = ''
  var label_suffix = ''
  if path ==# ''
    if !buflisted(buf) || filereadable(expand('%:p')) == 0
      Err('当前 buffer 不是文件（指定路径试试：:AgentAddFile path/to/file）')
      return {}
    endif
    full = expand('%:p')
    # 无参 = 当前 buffer：读 buffer 的**当前内容**而非磁盘文件——有未保存
    # 修改时注入的才是用户眼前看到的（读磁盘会把已改掉的旧内容喂给 agent）
    text = join(getbufline(buf, 1, '$'), "\n")
    if getbufvar(buf, '&modified')
      # 未保存标记写进标签，agent 与用户都知道这不是磁盘版本
      label_suffix = '（未保存）'
    endif
  else
    full = fnamemodify(path, ':p')
    if !filereadable(full)
      Err($'文件不存在：{full}')
      return {}
    endif
    text = join(readfile(full), "\n")
  endif
  return {
    kind: 'file',
    uri: 'file://' .. full,
    mime: MimeOf(full),
    text: ClampText(text),
    label: fnamemodify(full, ':t') .. label_suffix,
  }
enddef

# 选区：读 '< '> 标记（命令执行时 visual 已退出但标记仍在——buffer-local）
export def CollectSelection(): dict<any>
  var buf = bufnr('%')
  if filereadable(expand('%:p')) == 0
    Err('当前 buffer 不是文件，无法注入选区')
    return {}
  endif
  var p1 = getpos("'<")
  var p2 = getpos("'>")
  # 标记为 [0,0,0,0] = 本 buffer 从未有过选区（评审 W4：标记是 buffer-local）
  if p1[1] == 0 || p2[1] == 0
    Err('没有选区记录——先在 visual 模式选中文本')
    return {}
  endif
  var l1 = min([p1[1], p2[1]])
  var l2 = max([p1[1], p2[1]])
  var lines = getbufline(buf, l1, l2)
  # 字符/行内选区：收窄首尾行的列范围（'> 列可能是 v:e=2147483647，用行长度截断）
  if p1[2] > 1 || (p2[2] < len(lines[-1]) && p2[2] < 2147483647)
    var c1 = l1 == p1[1] ? p1[2] : 1
    var c2 = l2 == p2[1] ? min([p2[2], len(lines[-1])]) : len(lines[-1])
    if len(lines) == 1
      lines[0] = strpart(lines[0], c1 - 1, c2 - c1 + 1)
    else
      lines[0] = strpart(lines[0], c1 - 1)
      lines[-1] = strpart(lines[-1], 0, c2)
    endif
  endif
  var full = expand('%:p')
  return {
    kind: 'selection',
    uri: $'file://{full}#L{l1}-{l2}',
    mime: MimeOf(full),
    text: ClampText(join(lines, "\n")),
    label: $'{fnamemodify(full, ":t")}:{l1}-{l2}',
  }
enddef

# 诊断：quickfix 通用路径（design D7）。buf/lnum 由命令层显式传入——
# 从聊天窗调用时 bufnr('%') 是聊天 buffer，过滤会恒空
export def CollectDiagnostic(scope: string, buf: number, lnum: number): dict<any>
  var qf = getqflist()
  var hits: list<string> = []
  for item in qf
    # valid=0（已失效条目）与无行号条目不计（spec「注入诊断」）
    if !item->get('valid', 0) || item->get('bufnr', -1) != buf || item->get('lnum', 0) <= 0
      continue
    endif
    if scope ==# 'line' && item['lnum'] != lnum
      continue
    endif
    var path = fnamemodify(bufname(item['bufnr']), ':p')
    var t = item->get('type', '') == '' ? 'E' : item['type']
    add(hits, $'{path}:{item["lnum"]}: {t}: {item->get("text", "")}')
  endfor
  if empty(hits)
    Err(scope ==# 'line' ? '当前行无诊断' : '当前 buffer 无诊断')
    return {}
  endif
  return {
    kind: 'diag',
    uri: $'vim://diagnostics/{buf}',
    mime: 'text/plain',
    text: ClampText(join(hits, "\n")),
    label: $'诊断 ×{len(hits)}',
  }
enddef

# ---- 命令层入口（plugin 转发；负责采集 → session.AddContext 衔接） ----

export def AddFile(path: string)
  var item = CollectFile(path)
  if !empty(item)
    session.AddContext(item)
  endif
enddef

export def AddSelection()
  var item = CollectSelection()
  if !empty(item)
    session.AddContext(item)
  endif
enddef

export def AddDiagnostic(scope: string)
  # 当前窗口/光标即编辑窗口上下文（<cmd> 形态保证）
  var item = CollectDiagnostic(scope ==# '' ? 'line' : scope, bufnr('%'), line('.'))
  if !empty(item)
    session.AddContext(item)
  endif
enddef
