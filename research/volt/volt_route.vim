vim9script
# volt_route.vim — volt 式「声明式片段 → buffer 渲染」在 Vim9 上的最小实现
# 对照 volt：section(lines = [{text, hl, actions}, …]) → draw() → 可点击表
# 跑法: vim -Nu NONE -n -es -S research/volt/volt_route.vim -c 'qa!'
#   或:   vim -Nu NONE -n --not-a-term -S research/volt/volt_route.vim -c 'qa!'

export def NewBuffer(name: string): number
  var buf = bufadd(name)
  bufload(buf)
  setbufvar(buf, '&bufhidden', 'wipe')
  return buf
enddef

# 一行 = 若干片段。t 文本、hl 高亮组名、a 动作（可选）
export def RenderRow(buf: number, win: number, row: number, marks: list<dict<any>>): list<dict<any>>
  var text = ''
  var col = 1            # 显示列
  var props: list<list<any>> = []
  var clickables: list<dict<any>> = []
  for m in marks
    var w = strdisplaywidth(m.t)
    var type = TypeFor(m.hl)
    add(props, [strlen(text) + 1, strlen(m.t), type])
    if has_key(m, 'a')
      add(clickables, {start: col, end: col + w - 1, actions: m.a})
    endif
    text ..= m.t
    col += w
  endfor
  setbufline(buf, row, text)
  # prop_remove 只作用于「当前 buffer」——在目标窗口里执行
  win_execute(win, $'prop_remove({{id: {row}}})')
  for p in props
    prop_add(row, p[0], {type: p[2], length: p[1], id: row, bufnr: buf})
  endfor
  return clickables
enddef

var types: dict<string> = {}
def TypeFor(hl: string): string
  # 一个高亮组对应一个 prop type（prop type 本质是「高亮组的别名」）
  if !has_key(types, hl)
    var name = 'UikitP_' .. hl
    if index(prop_type_list(), name) < 0
      prop_type_add(name, {highlight: hl})
    endif
    types[hl] = name
  endif
  return types[hl]
enddef

export def Hit(clickables: list<dict<any>>, col: number): string
  for it in clickables
    if col >= it.start && col <= it.end
      return it.actions
    endif
  endfor
  return ''
enddef

# ---- 测试 ----
var rows: list<string> = []
def Check(name: string, cond: bool)
  add(rows, (cond ? 'PASS ' : 'FAIL ') .. name)
enddef

highlight UikitSel guifg=#eb6f92 ctermfg=204
highlight UikitOff guifg=#6e6a86 ctermfg=244
var b = NewBuffer('uikit-volt-route')
execute $'vertical rightbelow sbuffer {b}'
var ui_win = win_getid()
add(rows, '  窗口: winid=' .. ui_win .. ' bufwinnr=' .. bufwinnr(b))

# ① 复选框行：5 个片段、3 个可点击
var line = [
  {t: '  [x] ', hl: 'UikitSel', a: 'toggle-A'},
  {t: 'Option A   ', hl: 'UikitOff'},
  {t: '[ ] ', hl: 'UikitOff', a: 'toggle-B'},
  {t: 'Option B   ', hl: 'UikitOff'},
  {t: '[ ] ', hl: 'UikitOff', a: 'toggle-C'},
]
var click = RenderRow(b, ui_win, 1, line)
add(rows, '  行文本: [' .. getbufline(b, 1)[0] .. ']')
add(rows, '  可点击: ' .. join(map(copy(click), (_, c) => string(c.start) .. '-' .. string(c.end) .. ':' .. c.actions), '  '))
Check('B01 行文本由片段拼出', getbufline(b, 1)[0] ==# '  [x] Option A   [ ] Option B   [ ] ')
Check('B02 记录 3 个可点击片段', len(click) == 3)
Check('B03 textprop 分段高亮 5 条', len(prop_list(1, {bufnr: b})) == 5)
Check('B04 col 3 → toggle-A', Hit(click, 3) ==# 'toggle-A')
Check('B05 col 18 → toggle-B', Hit(click, 18) ==# 'toggle-B')
Check('B06 col 10 → 空', Hit(click, 10) ==# '')

# ② 局部重绘：点 B → 切换 → 只重画第 1 行
line[2].t = '[x] '
line[2].hl = 'UikitSel'
click = RenderRow(b, ui_win, 1, line)
Check('B07 重绘后文本更新', getbufline(b, 1)[0] =~# '^\s*\[x\] Option A\s*\[x\] Option B')
Check('B08 prop 不累积（仍 5 条）', len(prop_list(1, {bufnr: b})) == 5)

# ③ 多行 section：每行独立 id，局部重绘不影响别的行
var other = [{t: 'OTHER ROW', hl: 'UikitOff'}]
RenderRow(b, ui_win, 2, other)
RenderRow(b, ui_win, 3, other)
line[0].t = '[ ] '
line[0].hl = 'UikitOff'
click = RenderRow(b, ui_win, 1, line)
Check('B09 重绘第 1 行不影响 2/3 行', getbufline(b, 2)[0] ==# 'OTHER ROW' && getbufline(b, 3)[0] ==# 'OTHER ROW')
Check('B10 第 2/3 行 prop 仍在', len(prop_list(2, {bufnr: b})) == 1 && len(prop_list(3, {bufnr: b})) == 1)
Check('B11 第 1 行 prop 仍 5 条', len(prop_list(1, {bufnr: b})) == 5)

# ④ 多字节：命中表用显示列，prop 用字节
var cjk = [{t: '中文', hl: 'UikitSel', a: 'cjk'}, {t: 'ab', hl: 'UikitOff'}]
var cclick = RenderRow(b, ui_win, 4, cjk)
var pl = prop_list(4, {bufnr: b})
add(rows, '  多字节 prop: ' .. string(pl))
Check('B12 多字节 prop 第 1 条 length=6（「中文」= 6 字节）、第 2 条 col=7', pl[0].length == 6 && pl[1].col == 7)
Check('B13 多字节 命中：col 2 / col 4（汉字内部）→ cjk', Hit(cclick, 2) ==# 'cjk' && Hit(cclick, 4) ==# 'cjk')
Check('B14 多字节 命中：col 5（ab）→ 空', Hit(cclick, 5) ==# '')

# ⑤ nomodifiable：UI 只读时重绘会失败 → 框架需解锁
setbufvar(b, '&modifiable', 0)
var err = ''
try
  RenderRow(b, ui_win, 1, line)
catch
  err = v:exception
endtry
Check('B15 nomodifiable 下重绘报 E21（框架需解锁包住重绘）', err =~# 'E21')
setbufvar(b, '&modifiable', 1)

# ⑥ 性能：200 次整行重绘
var t0 = reltime()
for i in range(200)
  line[0].t = (i % 2 == 0 ? '[ ] ' : '[x] ')
  RenderRow(b, ui_win, 1, line)
endfor
add(rows, '  200 次整行重绘（setbufline + 5 prop）耗时(ms)=' .. float2nr(reltimefloat(reltime(t0)) * 1000))

writefile(rows, '/tmp/volt_route_result.txt')
execute 'bwipe! ' .. b
qa!
