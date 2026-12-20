vim9script
# uikit.vim — Vim9 原生 UI 组件框架 v0（对标 nui.nvim 的移植原型）
#
# 设计模式：组件 = 状态 dict + popup API + Vim9 闭包回调
#   - 状态全部收在 state dict，filter/callback 闭包捕获共享引用
#   - 上层插件 import 本文件，声明式创建组件，事件用闭包订阅
#   - 零依赖：不用 Lua/Python，仅 popup API + Vim9
#
# 用法（上层插件）：
#   import 'uikit.vim' as uikit
#   var m = uikit.Menu({
#     lines: ['Open', 'Save', 'Exit'],
#     on_select: (idx, text) => DoSomething(idx, text),
#     on_close: (r) => Cleanup(),
#   })
#   m.close()

# ===== Popup：基础弹层 =====
export def Popup(opts: dict<any>): dict<any>
  var state = {
    winid: 0,
    text: opts->get('text', []),
    on_close: opts->get('on_close', v:null),
  }
  var popts = {
    line: opts->get('line', 'cursor+1'),
    col: opts->get('col', 'cursor'),
    pos: 'topleft',
    border: opts->get('border', []),
    padding: opts->get('padding', [0, 1]),
    zindex: opts->get('zindex', 50),
    mapping: 0,
    callback: (w, r) => PopupClosed(state),
  }
  state.winid = popup_create(state.text, popts)
  return {
    winid: () => state.winid,
    set_text: (t: list<string>) => PopupSetText(state, t),
    close: () => popup_close(state.winid),
  }
enddef

def PopupSetText(state: dict<any>, t: list<string>)
  state.text = t
  popup_settext(state.winid, t)
enddef

def PopupClosed(state: dict<any>)
  if state.on_close != v:null
    call(state.on_close, [])
  endif
enddef

# ===== Menu：交互菜单 =====
export def Menu(opts: dict<any>): dict<any>
  var state = {
    winid: 0,
    lines: opts->get('lines', []),
    sel: 0,
    marker: opts->get('marker', '> '),
    on_select: opts->get('on_select', v:null),
    on_close: opts->get('on_close', v:null),
  }
  var popts = {
    line: opts->get('line', 'cursor+1'),
    col: opts->get('col', 'cursor'),
    pos: 'topleft',
    border: opts->get('border', []),
    padding: [0, 1],
    zindex: opts->get('zindex', 60),
    mapping: 0,
    filter: (w, key) => MenuKey(state, w, key),
    callback: (w, r) => MenuClosed(state, r),
  }
  state.winid = popup_create([''], popts)
  MenuRender(state)
  return {
    winid: () => state.winid,
    selected: () => state.sel,
    key: (key: string) => MenuKey(state, state.winid, key),
    select: (i: number) => MenuSelect(state, i),
    close: () => popup_close(state.winid),
  }
enddef

def MenuRender(state: dict<any>)
  var sel = state.sel
  var mk = state.marker
  var text = state.lines->mapnew((i, t) => (i == sel ? mk .. t : '  ' .. t))
  popup_settext(state.winid, text)
enddef

def MenuSelect(state: dict<any>, i: number)
  state.sel = i
  MenuRender(state)
enddef

def MenuKey(state: dict<any>, w: number, key: string): number
  var n = len(state.lines)
  if key ==# 'j' || key ==# "\<Down>"
    state.sel = (state.sel + 1) % n
    MenuRender(state)
    return 1
  elseif key ==# 'k' || key ==# "\<Up>"
    state.sel = (state.sel - 1) % n
    MenuRender(state)
    return 1
  elseif key ==# "\<CR>" || key ==# ' '
    popup_close(w, state.sel + 1)
    return 1
  elseif key ==# "\<Esc>" || key ==# 'q'
    popup_close(w, -1)
    return 1
  endif
  return 0
enddef

def MenuClosed(state: dict<any>, r: number)
  if r > 0 && state.on_select != v:null
    call(state.on_select, [r - 1, state.lines[r - 1]])
  endif
  if state.on_close != v:null
    call(state.on_close, [r])
  endif
enddef

# ===== Input：单行输入框 =====
export def Input(opts: dict<any>): dict<any>
  var state = {
    winid: 0,
    prompt: opts->get('prompt', '> '),
    text: '',
    on_submit: opts->get('on_submit', v:null),
    on_cancel: opts->get('on_cancel', v:null),
  }
  var popts = {
    line: opts->get('line', 'cursor+1'),
    col: opts->get('col', 'cursor'),
    pos: 'topleft',
    border: opts->get('border', []),
    padding: [0, 1],
    zindex: opts->get('zindex', 70),
    mapping: 0,
    filter: (w, key) => InputKey(state, w, key),
    callback: (w, r) => InputClosed(state, r),
  }
  state.winid = popup_create([''], popts)
  InputRender(state)
  return {
    winid: () => state.winid,
    text: () => state.text,
    key: (key: string) => InputKey(state, state.winid, key),
    close: () => popup_close(state.winid),
  }
enddef

def InputRender(state: dict<any>)
  popup_settext(state.winid, state.prompt .. state.text)
enddef

def InputKey(state: dict<any>, w: number, key: string): number
  if key ==# "\<CR>"
    popup_close(w, 0)
    return 1
  elseif key ==# "\<Esc>"
    popup_close(w, -1)
    return 1
  elseif key ==# "\<BS>"
    if len(state.text) > 0
      state.text = state.text[ : -2]
      InputRender(state)
    endif
    return 1
  elseif len(key) == 1
    state.text ..= key
    InputRender(state)
    return 1
  endif
  return 0
enddef

def InputClosed(state: dict<any>, r: number)
  if r == 0 && state.on_submit != v:null
    call(state.on_submit, [state.text])
  elseif r == -1 && state.on_cancel != v:null
    call(state.on_cancel, [state.text])
  endif
enddef
