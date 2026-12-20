vim9script
# volt_events.vim — volt 的事件模型在 Vim 上的实测
#   键盘点击、Tab 循环、鼠标点击的行列换算、hover 的替代
# 跑法: vim -Nu NONE -n -es -S research/volt/volt_events.vim -c 'qa!'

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

# 渲染一行；clickables 用「显示列」记账；prop 用「字节」定位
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
  # 先保证行数（prop_add 要求行已存在）——对应 volt 的 set_empty_lines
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

export def Hit(clickables: list<dict<any>>, col: number): string
  for it in clickables
    if col >= it.start && col <= it.end
      return it.actions
    endif
  endfor
  return ''
enddef

# 字节列 → 显示列：鼠标 / getcurpos 给的是字节列，命中表用显示列
# strpart(text, 0, n) 取前 n 字节（多字节字符在边界上才安全——鼠标落在字符首字节）
export def ByteColToDisplay(text: string, bytecol: number): number
  if bytecol <= 1
    return 1
  endif
  return strdisplaywidth(strpart(text, 0, bytecol - 1)) + 1
enddef

# ---- 测试 ----
var rows: list<string> = []
def Check(name: string, cond: bool)
  add(rows, (cond ? 'PASS ' : 'FAIL ') .. name)
enddef

highlight UikitSel guifg=#eb6f92 ctermfg=204
highlight UikitOff guifg=#6e6a86 ctermfg=244
var b = NewBuffer('uikit-volt-events')
execute $'vertical rightbelow sbuffer {b}'
var ui_win = win_getid()

var line1 = [{t: '  [ ] ', hl: 'UikitOff', a: 'A'}, {t: 'Item A', hl: 'UikitOff'}]
var line2 = [{t: '  [ ] ', hl: 'UikitOff', a: 'B'}, {t: 'Item B', hl: 'UikitOff'}]
var line3 = [{t: '  [ ] ', hl: 'UikitOff', a: 'C'}, {t: 'Item C', hl: 'UikitOff'}]
var table: dict<list<dict<any>>> = {
  1: RenderRow(b, ui_win, 1, line1),
  2: RenderRow(b, ui_win, 2, line2),
  3: RenderRow(b, ui_win, 3, line3),
}
var click_rows = sort(keys(table)->mapnew((_, k) => str2nr(k)))
Check('E01 3 行各有 1 个可点击片段', len(table[1]) == 1 && len(table[2]) == 1 && len(table[3]) == 1)
Check('E02 可点击行号 = [1, 2, 3]', click_rows == [1, 2, 3])

# ① 键盘点击：光标位置 → 命中（volt 的 handle_click(buf, "keyb")）
def KeybClick(): string
  var pos = getcurpos()
  var row = pos[1]
  if !has_key(table, row)
    return ''
  endif
  # getcurpos()[2] 是字节列；用 virtcol 拿显示列
  return Hit(table[row], virtcol('.'))
enddef
call cursor(2, 4)
Check('E03 光标在 (2,4) → 键盘点击命中 B', KeybClick() ==# 'B')
call cursor(1, 10)
Check('E04 光标在 (1,10)（Item A 文字上，无动作）→ 空', KeybClick() ==# '')

# ② Tab 循环：跳到下一个有可点击片段的行（volt 的 cycle_clickables）
def CycleClickables(step: number): number
  var cur = getcurpos()[1]
  if step > 0
    for r in click_rows
      if r > cur
        cursor(r, 3)
        return r
      endif
    endfor
  else
    for r in reverse(copy(click_rows))
      if r < cur
        cursor(r, 3)
        return r
      endif
    endfor
  endif
  return 0
enddef
call cursor(1, 3)
Check('E06 Tab 从行 1 → 行 2', CycleClickables(1) == 2)
Check('E07 Tab 从行 2 → 行 3', CycleClickables(1) == 3)
Check('E08 Tab 在最后一行 → 不动（返回 0）', CycleClickables(1) == 0)
Check('E09 S-Tab 从行 3 → 行 2', CycleClickables(-1) == 2)

# ③ 字节列 → 显示列（鼠标点击的换算）
Check('E10 ASCII：字节列 4 → 显示列 4', ByteColToDisplay('  [ ] Item A', 4) == 4)
Check('E11 ASCII：字节列 1 → 显示列 1', ByteColToDisplay('  [ ] Item A', 1) == 1)
# 多字节行：命中表用显示列
var cjk = [{t: '  [ ] ', hl: 'UikitOff', a: 'CJK'}, {t: '中文项目', hl: 'UikitOff'}]
var cclick = RenderRow(b, ui_win, 5, cjk)
Check('E12 多字节行：可点击片段占满「  [ ] 」显示列 1-6', cclick[0].start == 1 && cclick[0].end == 6)
call cursor(4, 1)
Check('E05 光标在无片段的空行（第 4 行）→ 空', KeybClick() ==# '')
var cjk_text = getbufline(b, 5)[0]
# 第 2 个汉字「文」的起始字节 = 6(空格+括号) + 3(中) + 1 = 10 → 显示列 = 2+4+2+1 = 9
Check('E13 多字节：「文」首字节 10 → 显示列 9', ByteColToDisplay(cjk_text, 10) == 9)
Check('E14 多字节：「中」首字节 7 → 显示列 7', ByteColToDisplay(cjk_text, 7) == 7)
# 鼠标点在「[」上（字节列 3）→ 显示列 3 → 命中 CJK
Check('E15 多字节：字节列 3 → 显示列 3 → 命中 CJK', Hit(cclick, ByteColToDisplay(cjk_text, 3)) ==# 'CJK')

# ④ hover 的替代：CursorMoved（Vim 没有 MouseMove 事件）
var hover_row = 0
def OnCursorMoved(): number
  # 记录到 script 级变量——通过返回值，避免 def 里直接写 g:
  return getcurpos()[1]
enddef
# 实际触发：用 :normal 移动光标（cursor() 不触发 CursorMoved）
def RecordHover()
  g:uikit_hover_row = getcurpos()[1]
enddef
# autocmd 的命令串继承 vim9 语境——不能 :let，要调函数（E1126）
autocmd CursorMoved <buffer> call s:RecordHover()
doautocmd CursorMoved
Check('E16 CursorMoved 能拿到光标行号', get(g:, 'uikit_hover_row', 0) == getcurpos()[1])

execute 'bwipe! ' .. b
writefile(rows, '/tmp/volt_events_result.txt')
qa!
