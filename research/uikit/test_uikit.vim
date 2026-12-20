vim9script
# test_uikit.vim — uikit.vim 框架 headless 测试（正确 Vim9 语法版）
# 运行：vim --not-a-term -Nu NONE -n -S test_uikit.vim
# 注意：闭包体必须为纯函数调用（lambda 只支持表达式），
#       回调里要写状态时引用顶层 def。

import './uikit.vim' as uikit

var results: list<string> = []
var record = {
  picked: 'none', closed: -100, submitted: '__', cancelled: false,
  pop_closed: false,
}

def Check(name: string, cond: bool)
  add(results, (cond ? 'PASS ' : 'FAIL ') .. name)
enddef

# 回调实现（顶层 def，闭包体只做调用转发）
def OnMenuSelect(i: number, t: string)
  record.picked = t
enddef
def OnMenuClose(r: number)
  record.closed = r
enddef
def OnSubmit(t: string)
  record.submitted = t
enddef
def OnCancel(t: string)
  record.cancelled = true
enddef
def OnPopupClose()
  record.pop_closed = true
enddef

# ========== 测试 1：Menu 选择 ==========
def TestMenu()
  record.picked = 'none'
  record.closed = -100
  var m = uikit.Menu({
    lines: ['apple', 'banana', 'cherry'],
    on_select: (i, t) => OnMenuSelect(i, t),
    on_close: (r) => OnMenuClose(r),
  })
  Check('menu_created', m.winid() > 0)
  # 程序化模拟用户选第 3 项（popup_close 带结果触发 callback 链）
  popup_close(m.winid(), 3)
  sleep 30m
  Check('menu_selected_text', record.picked == 'cherry')
  Check('menu_closed_result', record.closed == 3)
enddef

# ========== 测试 2：Menu 取消 ==========
def TestMenuCancel()
  record.picked = 'none'
  record.closed = -100
  var m = uikit.Menu({
    lines: ['x', 'y'],
    on_select: (i, t) => OnMenuSelect(i, t),
    on_close: (r) => OnMenuClose(r),
  })
  popup_close(m.winid(), -1)
  sleep 30m
  Check('menu_cancel_closed', record.closed == -1)
  Check('menu_cancel_no_select', record.picked == 'none')
enddef

# ========== 测试 3：Input 提交 ==========
def TestInput()
  record.submitted = '__'
  var m = uikit.Input({
    prompt: 'name> ',
    on_submit: (t) => OnSubmit(t),
    on_cancel: (t) => OnCancel(t),
  })
  Check('input_created', m.winid() > 0)
  # 逐字符输入 'neo' → BS → 'n' → CR：期望 'nen'
  for c in ['n', 'e', 'o']
    m.key(c)
  endfor
  m.key("\<BS>")
  m.key('n')
  Check('input_buffered_text', m.text() == 'nen')
  m.key("\<CR>")
  sleep 30m
  Check('input_submitted', record.submitted == 'nen')
enddef

# ========== 测试 4：Input 取消 ==========
def TestInputCancel()
  record.cancelled = false
  var m = uikit.Input({
    on_cancel: (t) => OnCancel(t),
  })
  m.key('a')
  m.key("\<Esc>")
  sleep 30m
  Check('input_cancelled', record.cancelled)
enddef

# ========== 测试 5：Popup 展示与关闭 ==========
def TestPopup()
  record.pop_closed = false
  var p = uikit.Popup({
    text: ['line1', 'line2'],
    on_close: () => OnPopupClose(),
  })
  Check('popup_created', p.winid() > 0)
  p.set_text(['updated'])
  sleep 30m
  Check('popup_set_text', getbufline(winbufnr(p.winid()), 1)->join() == 'updated')
  p.close()
  sleep 30m
  Check('popup_closed_cb', record.pop_closed)
enddef

# ========== 执行 ==========
TestMenu()
TestMenuCancel()
TestInput()
TestInputCancel()
TestPopup()

writefile(results, '/tmp/uikit_test_result.txt')
qall!
