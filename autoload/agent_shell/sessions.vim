vim9script
# sessions.vim — 会话登记表（按工作目录隔离、LRU 持久化）与列表状态
#
# 设计（isolate-registry-by-cwd design D1–D6）：
#   条目 {preset, sessionId, title, cwd, lastUsed}；cwd 是会话的原始目录，也是它的归属键
#   存储 ~/.cache/agent-shell-vim/sessions.json（g:agent_shell_registry_path 可覆盖）
#   **无内存副本**：唯一的写入口 WriteRegistry(Mutate)——读盘 → Mutate(完整列表) → 写回；
#   读（Latest / Registry）也直接读盘。多个 Vim 并发写时只动自己那一桶，其余原样保留。
#   （此前的「进程内读一次 + 整份覆盖」让后写的 Vim 抹掉先写的——2026-12-13 实测复现）
#   每目录 LRU cap 20；cwd 为空的条目在「公共区」，所有目录可见、不占 cap 名额
#   list_entries: 最近一次 session/list 结果（序号选择的依据）
# 依赖：sessions → session（RPC）+ render（渲染）；session 握手/load 成功后回调
# Register（session → sessions 单向边；render 不依赖本模块）。

import autoload './session.vim'
import autoload './render.vim'

var list_entries: list<dict<any>> = []
const REG_CAP = 20
# 损坏文件「只警告一次」：记下已警告过的路径（去掉「只读一次」的缓存后靠它保证）
var corrupt_warned_path = ''

# ---------- 归属键 ----------

# 空 / 非 string → ''（公共区）；否则展开成绝对路径并去掉尾部斜杠。
# 三个实测坑（design D1）：fnamemodify('', ':p') 返回**当前目录**（所以先判空）；
# ':p' **不统一尾斜杠**（所以要 substitute）；'/' 会被 substitute 成空（所以特判）
def CwdKey(cwd: any): string
  if type(cwd) != v:t_string || cwd ==# ''
    return ''
  endif
  var p = fnamemodify(cwd, ':p')
  return p ==# '/' ? '/' : substitute(p, '/\+$', '', '')
enddef

def RegPath(): string
  if exists('g:agent_shell_registry_path') && type(g:agent_shell_registry_path) == v:t_string && g:agent_shell_registry_path !=# ''
    return expand(g:agent_shell_registry_path)
  endif
  return expand('~/.cache/agent-shell-vim/sessions.json')
enddef

# ---------- 读 ----------

# 每次都读盘。文件不存在 / 解析失败 → []。**读路径不覆写损坏文件**——
# 另一个 Vim 可能正在写，把它当损坏、用空表覆写会把全表清空。
# 解析失败只在「同一路径首次」警告（corrupt_warned_path），成功一次后复位。
# return 必须在 try 内：文件是 "[123]" 这种非 dict 数组时，返回类型检查处会抛 E1012
def ReadRegistryFile(path: string): list<dict<any>>
  var out: list<dict<any>> = []
  if !filereadable(path)
    return out
  endif
  try
    var raw = readfile(path)->get(0, '')
    if raw ==# ''
      corrupt_warned_path = ''
      return out
    endif
    var parsed = json_decode(raw)
    if type(parsed) != v:t_list
      throw 'registry: not a list'
    endif
    # 只接受 dict 元素（手工编辑过的文件可能有别的）
    for e in parsed
      if type(e) == v:t_dict
        add(out, e)
      endif
    endfor
    corrupt_warned_path = ''
    return out
  catch
    if path !=# corrupt_warned_path
      corrupt_warned_path = path
      render.Log('SESS', '登记表读取失败（文件保持原样）：' .. v:exception)
    endif
    return out
  endtry
enddef

# 当前目录可见的条目：自己的目录在前，公共区在后。**不依赖磁盘上的顺序**——
# 别的 Vim 写盘后的顺序不可控，显式分两步（design D5）
def VisibleEntries(on_disk: list<dict<any>>): list<dict<any>>
  var mine_key = CwdKey(getcwd())
  var mine = mine_key ==# '' ? []
        \ : filter(copy(on_disk), (_, e) => CwdKey(e->get('cwd', '')) ==# mine_key)
  var shared = filter(copy(on_disk), (_, e) => CwdKey(e->get('cwd', '')) ==# '')
  return mine + shared
enddef

# ---------- 写：唯一的入口 ----------

def WriteRegistry(Mutate: func(list<dict<any>>): list<dict<any>>)
  var path = RegPath()
  var next = Mutate(ReadRegistryFile(path))
  try
    mkdir(fnamemodify(path, ':h'), 'p')
    writefile([json_encode(next)], path)
  catch
    # 无内存副本后写失败就是没存上——不再静默（下一次读看不到这次的登记）
    render.Log('SESS', '登记表写入失败：' .. v:exception)
  endtry
enddef

# 「只动 target 这一桶」的拆分——只有 Register 用（RemoveEntry 按 sessionId 跨桶删）
def Split(on_disk: list<dict<any>>, target: string): list<list<dict<any>>>
  var bucket = filter(copy(on_disk), (_, e) => CwdKey(e->get('cwd', '')) ==# target)
  var rest = filter(copy(on_disk), (_, e) => CwdKey(e->get('cwd', '')) !=# target)
  return [bucket, rest]
enddef

# ---------- 登记 / 清理 / 查询 ----------

# cwd 是会话的原始目录（不是「谁登记的」）：在 X 恢复了 Y 的会话，它仍属于 Y。
# 去重只在目标桶内（桶内唯一，不是全局唯一）。目录桶裁 REG_CAP；公共区不裁。
export def Register(preset: string, sessionId: string, title: string, cwd: any = '')
  var target = CwdKey(cwd)
  WriteRegistry((on_disk: list<dict<any>>): list<dict<any>> => {
    var [bucket, rest] = Split(on_disk, target)
    var kept = filter(copy(bucket), (_, e) => e->get('sessionId', '') !=# sessionId)
    # dict 必须写在一行：块 lambda（=> { … }）体内的**跨行** dict 字面量会炸
    # E723 Missing end of Dictionary——行尾的「{」被优先解析成块的开始。对照实验
    # 实证（2026-12-13）：var entry = { 换行、方括号键都一样炸，只有单行不炸
    var entry = {preset: preset, sessionId: sessionId, title: title, cwd: target, lastUsed: strftime('%Y-%m-%dT%H:%M:%S')}
    insert(kept, entry, 0)
    if target !=# ''
      kept = slice(kept, 0, REG_CAP)
      # 迁移：条目进了目录桶，公共区里同 sessionId 的旧条目删掉（design D4）
      rest = filter(rest, (_, e) => !(CwdKey(e->get('cwd', '')) ==# ''
        && e->get('sessionId', '') ==# sessionId))
    endif
    return kept + rest
  })
enddef

# 测试隔离入口（生产代码勿用）：只清内存里的「已警告路径」，不碰任何文件
export def ResetForTest()
  corrupt_warned_path = ''
enddef

# 当前目录可见的条目（自己的目录在前，公共区在后）——仅测试在用
export def Registry(): list<dict<any>>
  return VisibleEntries(ReadRegistryFile(RegPath()))
enddef

# 按 sessionId 跨桶删：清理的是「这个会话失效了」，对所有目录都失效。
# 有变化才写——空操作不写盘，文件损坏时也不会被空表覆写
export def RemoveEntry(sessionId: string)
  WriteRegistry((on_disk: list<dict<any>>): list<dict<any>> => {
    var kept = filter(copy(on_disk), (_, e) => e->get('sessionId', '') !=# sessionId)
    return len(kept) < len(on_disk) ? kept : on_disk
  })
enddef

# 无参恢复的目标：当前目录的最近一条；没有则公共区的最近一条
export def Latest(): dict<any>
  var visible = VisibleEntries(ReadRegistryFile(RegPath()))
  return empty(visible) ? {} : copy(visible[0])
enddef

# ---------- 列表状态与渲染 ----------

export def ListEntries(): list<dict<any>>
  return copy(list_entries)
enddef

export def SetListEntries(entries: list<dict<any>>)
  list_entries = copy(entries)
enddef

export def ClearListEntries()
  list_entries = []
enddef

# 按序号取条目（1-based；无效返回空 dict）
export def EntryByNumber(n: number): dict<any>
  if n < 1 || n > len(list_entries)
    return {}
  endif
  return copy(list_entries[n - 1])
enddef

# 渲染到聊天 buffer（design D3：[SESS] 行首 [ 复用发送防线）
export def RenderList(entries: list<dict<any>>)
  SetListEntries(entries)
  if empty(entries)
    render.Log('SESS', '无历史会话（:AgentSessionList 刷新）')
    return
  endif
  render.Log('SESS', '── 会话列表（:AgentSessionLoad <序号> 恢复）──')
  var i = 1
  for e in entries
    var title = e->get('title', '') ==# '' ? '(未命名)' : e['title']
    var ts = e->get('updatedAt', '')
    if len(ts) >= 16
      ts = strpart(ts, 5, 11)  # MM-DDTHH:MM 截断显示（design N4）
    endif
    var cwd_tail = fnamemodify(e->get('cwd', ''), ':t')
    render.Log('SESS', $'{i}. {title}  ({ts}, {cwd_tail})')
    i += 1
  endfor
enddef

# ---------- 高层操作（命令入口调用） ----------

export def ListSessions()
  if !session.Running()
    render.Log('SESS', 'agent 未启动，先 :AgentStart [preset]')
    return
  endif
  if session.IsBusy()
    render.Log('SESS', '轮次进行中，稍后再试')
    return
  endif
  session.RequestList()
enddef

# defer-switch-until-idle：busy 时的两种提示。load / new 告知可加 !；
# :AgentSessionList 没有 !（只读），它的提示不含后半句
const BUSY_HINT = '轮次进行中，稍后再试'
const BUSY_HINT_BANG = '轮次进行中，稍后再试（加 ! 可等本轮结束后自动切换）'

# 命令分发：:AgentSessionLoad 无参→登记表最近一条；带参→列表序号；cancel→取消待切换
export def LoadDispatch(arg: string, force: number = 0)
  # cancel 先于一切（忙不忙、带不带 ! 都一样）。必须 trim：<q-args> 保留**尾部**
  # 空格（':AgentSessionLoad cancel  ' 得 'cancel  '），不 trim 会落到
  # LoadByNumber(str2nr('cancel  ')) = LoadByNumber(0) →「序号无效」
  if trim(arg) ==# 'cancel'
    session.CancelDeferredSwitch()
    return
  endif
  if arg ==# ''
    LoadLatest(force)
  else
    LoadByNumber(str2nr(arg), force)
  endif
enddef

export def LoadByNumber(n: number, force: number = 0)
  if session.IsBusy()
    # 带 !：登记待切换。先解析目标——序号无效时没有东西可登记，报原来的提示
    if force
      var target = EntryByNumber(n)
      if empty(target)
        render.Log('SESS', $'序号无效（1-{len(ListEntries())}），先 :AgentSessionList')
        return
      endif
      # 存快照：等待期间列表可能被刷新，序号就指向别的会话了
      session.DeferSwitch('load', target, false)
      return
    endif
    render.Log('SESS', BUSY_HINT_BANG)
    return
  endif
  # verify SUGGESTION ⑤：带参 load 的 agent 未启动提示（scenario 8 可达）
  if !session.Running()
    render.Log('SESS', 'agent 未启动：先 :AgentStart，或用无参 :AgentSessionLoad 自动恢复')
    return
  endif
  var entry = EntryByNumber(n)
  if empty(entry)
    render.Log('SESS', $'序号无效（1-{len(ListEntries())}），先 :AgentSessionList')
    return
  endif
  session.LoadEntry(entry, false)
enddef

# 无参 load：登记表最近一条；agent 未运行时自动启动（三段异步链入口）
export def LoadLatest(force: number = 0)
  if session.IsBusy()
    if force
      # 无参 !：登记本目录最近的一条。没有目标可登记时报原来的空提示
      var latest = Latest()
      if !empty(latest)
        # from_registry = true：自动执行时 load 失败要走「失效条目降级」
        session.DeferSwitch('load', latest, true)
        return
      endif
    endif
    render.Log('SESS', force ? BUSY_HINT_BANG : BUSY_HINT)
    return
  endif
  var entry = Latest()
  if empty(entry)
    # 区分两种「没有」（isolate-registry-by-cwd design D5）：登记表完全没有条目，
    # 还是只有别的目录的。后者要说清楚——用户的会话可能都在，只是不在这个目录
    if empty(ReadRegistryFile(RegPath()))
      render.Log('SESS', '登记表为空，无可恢复会话；用 :AgentSessionList 从 agent 历史选择')
    else
      render.Log('SESS', $'当前目录没有登记的会话（{CwdKey(getcwd())}）；用 :AgentSessionLoad <序号> 选其他目录的，或 :AgentSessionList')
    endif
    return
  endif
  if session.Running()
    session.LoadEntry(entry, true)
  else
    render.Log('SESS', $'agent 未运行，按登记 preset「{entry["preset"]}」自动启动…')
    session.StartWithPendingLoad(entry)
  endif
enddef

export def NewSession(force: number = 0)
  if !session.Running()
    render.Log('SESS', 'agent 未启动，先 :AgentStart [preset]')
    return
  endif
  if session.IsBusy()
    if force
      session.DeferSwitch('new')
      return
    endif
    render.Log('SESS', BUSY_HINT_BANG)
    return
  endif
  session.RequestNew()
enddef

# :AgentSteer [text?]（无参=转发输入区提取；带参直发）
export def SteerDispatch(arg: string)
  if arg ==# ''
    # 经 render 提取（复用 SteerInput 全逻辑）
    call agent_shell#render#SteerInput()
  else
    session.SteerText(arg)
  endif
enddef

# :AgentMode [modeId?]（无参列表/带参切换）
export def ModeDispatch(arg: string)
  if arg ==# ''
    session.ShowModes()
  else
    session.SetMode(arg)
  endif
enddef

export def ShowCurrent()
  var sid = session.SessionId()
  var title = session.Title()
  var preset = session.CurrentPreset()
  if sid ==# ''
    render.Log('SESS', $'当前无活跃会话（preset: {preset}）')
  else
    render.Log('SESS', $'preset={preset}  session={sid}' .. (title !=# '' ? $'  title={title}' : ''))
  endif
enddef
