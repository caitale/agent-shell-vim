" test_vim9_context.vim — vim9 调用语境回归（2026-12-05 用户报 E1126）
" 背景：win_execute 命令字符串继承调用方脚本语境——用户 vimrc 是
" vim9script 时 'let g:...' 直接 E1126；既有测试全是 legacy 语境漏掉。
" 本文件整体 vim9script（真实用户 vimrc 形态）：带窗口调 render 路径。
" 结果写 /tmp/as_vim9_ctx_result.txt（两行 PASS/FAIL，父测试读判）。
vim9script

set rtp^=/Users/tale/workspace/vim/agent-shell-vim
source /Users/tale/workspace/vim/agent-shell-vim/plugin/agent-shell.vim
const RESULT = '/tmp/as_vim9_ctx_result.txt'
writefile([], RESULT)

def Report(name: string, ok: bool)
  writefile([(ok ? 'PASS ' : 'FAIL ') .. name], RESULT, 'a')
enddef

# vim9 def 内调渲染（真实用户形态）
def RenderProbe()
  agent_shell#render#Open('right')
  agent_shell#render#Log('UI', 'vim9-ctx-line-1')
  agent_shell#render#Log('UI', 'vim9-ctx-line-2')
enddef

def Main()
  try
    RenderProbe()
    var w = bufwinnr(bufnr('agent-shell-chat'))
    if w == -1
      Report('vim9_context_no_e1126', false)
      return
    endif
    # 走到这里无 E1126：采样/滚动路径在 vim9 语境下存活
    Report('vim9_context_no_e1126', true)
    # 光标锚断言：开窗贴尾追加后跟随应发生（光标在底部区）
    win_execute(win_getid(w), 'call setbufvar(bufnr(), "as_vim9_dot", line("."))')
    var dot = getbufvar(bufnr('agent-shell-chat'), 'as_vim9_dot', 0)
    var total = len(getbufline(bufnr('agent-shell-chat'), 1, '$'))
    Report('vim9_context_follow_works', dot >= total - 2)
    # 清理（防污染主测试进程同 buffer 名）
    win_execute(win_getid(w), 'close')
    execute 'bdelete! ' .. bufnr('agent-shell-chat')
  catch
    Report('vim9_context_no_e1126', false)
    writefile(['ERR: ' .. v:exception], RESULT, 'a')
  endtry
enddef

Main()
qa!
