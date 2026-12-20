vim9script
# uikit_async.vim — 异步：job 回调里更新 UI（uikit 路线图第 5 项）
#   场景：ACP agent 的流式输出到达 → 回调里重绘 popup / buffer 行
# 跑法: vim -Nu NONE -n -es -S research/uikit/uikit_async.vim -c 'qa!'

var rows: list<string> = []
def Check(name: string, cond: bool)
  add(rows, (cond ? 'PASS ' : 'FAIL ') .. name)
enddef

export def NewBuffer(name: string): number
  var buf = bufadd(name)
  bufload(buf)
  setbufvar(buf, '&bufhidden', 'wipe')
  return buf
enddef
var types: dict<string> = {}
def TypeFor(hl: string): string
  if !has_key(types, hl)
    var name = 'UikitP_' .. hl
    if index(prop_type_list(), name) < 0
      prop_type_add(name, {highlight: hl})
    endif
    types[hl] = name
  endif
  return types[hl]
enddef
export def RenderRow(buf: number, win: number, row: number, marks: list<dict<any>>): list<dict<any>>
  var text = ''
  var col = 1
  var props: list<list<any>> = []
  var clickables: list<dict<any>> = []
  for m in marks
    var w = strdisplaywidth(m.t)
    add(props, [strlen(text) + 1, strlen(m.t), TypeFor(m.hl)])
    if has_key(m, 'a')
      add(clickables, {start: col, end: col + w - 1, actions: m.a})
    endif
    text ..= m.t
    col += w
  endfor
  while len(getbufline(buf, 1, '$')) < row
    appendbufline(buf, '$', '')
  endwhile
  setbufline(buf, row, text)
  win_execute(win, $'prop_remove({{id: {row}}})')
  for p in props
    prop_add(row, p[0], {type: p[2], length: p[1], id: row, bufnr: buf})
  endfor
  return clickables
enddef

highlight UikitSel guifg=#eb6f92 ctermfg=204
highlight UikitOff guifg=#6e6a86 ctermfg=244
highlight UikitStream guifg=#e0d6c3 ctermfg=254

# 等 job 结束：用 exit_cb 设的标志当状态锚——不用 job_status()
#（vim9 把 job_status() 的返回类型声明成 string，运行时才是 dict：E1012 / E1229）
var exited = false
def WaitDead(timeout_s: float): bool
  var deadline = reltimefloat(reltime()) + timeout_s
  while reltimefloat(reltime()) < deadline
    if g:uikit_job_exited
      return true
    endif
    sleep 20m
  endwhile
  return false
enddef

var b = NewBuffer('uikit-async')
execute $'vertical rightbelow sbuffer {b}'
var ui_win = win_getid()
RenderRow(b, ui_win, 1, [{t: '  [ ] ', hl: 'UikitOff', a: 'toggle'}, {t: 'streaming...', hl: 'UikitOff'}])

# ① job_out_cb 闭包：回调里重绘 buffer 行（ACP 的 agent_message_chunk 到达时就这么干）
var got: list<string> = []
g:uikit_job_exited = false
def JobExit()
  g:uikit_job_exited = true
  add(got, '__exit__')
enddef
def OnChunk(_ch: channel, msg: any)
  # out_cb 签名是 (channel, msg)；msg 可能是 string 或 list<string>——分块到达
  var text = type(msg) == v:t_list ? join(msg, "\n") : string(msg)
  add(got, text)
  # 回调里直接重绘（nomodifiable 的 buffer 要先解锁——这里 buffer 可写）
  var row = len(got) + 1
  RenderRow(b, ui_win, row, [{t: '  │ ' .. text, hl: 'UikitStream'}])
enddef

# 用一个子进程分 3 次吐数据（模拟流式）
var cmd = ['sh', '-c', 'for i in 1 2 3; do echo "chunk $i"; sleep 0.05; done']
var j = job_start(cmd, {
  out_cb: OnChunk,
  exit_cb: (_j: job, _code: number) => JobExit(),
})
# 等它跑完（状态锚：job 是否结束 + 行数）
var dead1 = WaitDead(5.0)
Check('A01 job 跑完（status=dead）', dead1)
Check('A02 收到 3 个 chunk + exit', len(got) == 4 && got[3] ==# '__exit__')
Check('A03 每个到达的 chunk 都重绘成了一行', len(getbufline(b, 1, '$')) >= 4)
Check('A04 第 2 行文本 = chunk 1', getbufline(b, 2)[0] =~# 'chunk 1')
Check('A05 第 4 行文本 = chunk 3', getbufline(b, 4)[0] =~# 'chunk 3')
Check('A06 每行都挂上了 textprop', len(prop_list(2, {bufnr: b})) == 1 && len(prop_list(4, {bufnr: b})) == 1)

# ② timer 驱动的 UI 刷新（另一个异步源：轮询 / 超时）
var ticks = 0
def OnTick(_t: number)   # timer_start() 返回 number，vim9 没有 timer 类型（E1010）
  ticks += 1
enddef
var tm = timer_start(10, OnTick, {repeat: 3})
sleep 120m
timer_stop(tm)
Check('A07 timer 回调触发 ≥ 3 次', ticks >= 3)

# ③ popup 在 job 回调里更新（uikit.vim 的 Popup.set_text）
import './uikit.vim' as uikit
var p = uikit.Popup({text: ['waiting...']})
var popup_updated = false
def JobExit2()
  g:uikit_job_exited = true
enddef
def OnPopupChunk(_ch: channel, msg: any)
  var text = type(msg) == v:t_list ? join(msg, "\n") : string(msg)
  p.set_text(['got: ' .. text])
  popup_updated = true
enddef
g:uikit_job_exited = false
var j2 = job_start(['sh', '-c', 'echo done'], {out_cb: OnPopupChunk, exit_cb: (_j: job, _code: number) => JobExit2()})
var dead2 = WaitDead(5.0)
Check('A08 job 回调里更新了 popup 文本', popup_updated)
Check('A09 popup buffer 显示了新文本', getbufline(winbufnr(p.winid()), 1)[0] =~# 'got:')
p.close()

execute 'bwipe! ' .. b
writefile(rows, '/tmp/uikit_async_result.txt')
qa!
