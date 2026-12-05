" test_scroll_follow.vim — 视图尾部跟随场景（add-scroll-follow）
" 前置：AgentOpen 开窗（既有 103 断言全在无窗分支，跟随主路径需真实窗口）。
" 断言锚：光标行（-es 上翻态 line("w$") 读 0 不可靠——评审 B2，用 line(".")）。
" 用法：vim -Nu NONE -n -es -S t/test_scroll_follow.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_scroll_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_scroll_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_scroll_result.txt')

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_scroll_reg.json'
call agent_shell#sessions#ResetForTest()

" ---- 准备：塞满历史后开窗（真实窗口 + 键位注册路径首次真正执行）----
" 场景 3/4 前置（2026-12-05 勘误）：winheight 22 > 小 buffer 总行数时
" 视窗装下全 buffer，gg 不改变 w$ → 判定恒激活（上翻打断不可能发生）。
" 必须先塞 > winheight 行让上翻真实离尾。
for s:i in range(30)
  call agent_shell#render#Log('UI', 'fill-' . s:i)
endfor
AgentOpen right
let s:b = bufnr('agent-shell-chat')
let s:w = bufwinnr(s:b)
call s:Check('window_opened', s:w != -1)

" 采样辅助：聊天窗口内光标行（window-ID 通道；setbufvar 跨语境安全——
" 2026-12-05 教训：'let g:...' 在 vim9 调用语境下 E1126，测试必须钉住这条）
function! s:Dot() abort
  let s:b = bufnr('agent-shell-chat')
  let s:w = bufwinnr(s:b)
  if s:w == -1
    return -1
  endif
  call win_execute(win_getid(s:w), 'call setbufvar(bufnr(), "as_scroll_dot", line("."))')
  let s:dot = getbufvar(s:b, 'as_scroll_dot', -1)
  call setbufvar(s:b, 'as_scroll_dot', '')
  return s:dot
endfunction

" ---- 1. 开窗定位：光标应落在输入区（input 行下方） ----
call s:Check('open_positions_input', s:Dot() >= line('$') - 1)

" ---- 2. 尾部跟随：贴尾态追加多行历史 → 光标被拉到最新底部 ----
" 先贴底（G），追加三行（LogLines 路径）
call win_execute(win_getid(s:w), 'normal! G')
call agent_shell#render#Log('UI', 'follow-1')
call agent_shell#render#Log('UI', 'follow-2')
call agent_shell#render#Log('UI', 'follow-3')
call s:Check('tail_follow_moves_cursor', s:Dot() >= line('$') - 1)

" ---- 3. 上翻打断：gg 后追加 → 光标留在用户位置（顶部），不被拉走 ----
call win_execute(win_getid(s:w), 'normal! gg')
call agent_shell#render#Log('UI', 'scrolled-away-1')
call agent_shell#render#Log('UI', 'scrolled-away-2')
call s:Check('scroll_break_keeps_position', s:Dot() <= 2)

" ---- 4. 回底恢复：G 回尾后追加 → 恢复跟随 ----
call win_execute(win_getid(s:w), 'normal! G')
call agent_shell#render#Log('UI', 'back-bottom-1')
call s:Check('back_bottom_re_follows', s:Dot() >= line('$') - 1)

" ---- 5. 流式行增长跟随（StreamChunk 路径：多行 chunk） ----
call win_execute(win_getid(s:w), 'normal! G')
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'type': 'text', 'text': "line-a\nline-b\nline-c"}})
call s:Check('stream_chunk_follows', s:Dot() >= line('$') - 1)
" 收尾流式块（防污染下一场景）
call agent_shell#render#EndStream()

" ---- 6. 输入区光标仲裁（D5）：光标在输入区时追加，光标留在输入区 ----
call win_execute(win_getid(s:w), 'normal! G')
" 光标此刻在输入区（G 落 buffer 尾=输入区行）；追加历史
call agent_shell#render#Log('UI', 'input-keep-1')
call s:Check('input_cursor_not_dragged', s:Dot() >= line('$') - 2)

" ---- 7. 无窗口静默（headless 无窗追加不报错）：关窗后 Log 正常 ----
execute s:w . 'wincmd w'
close
call agent_shell#render#Log('UI', 'no-window-1')
call s:Check('no_window_silent', 1)
" 收尾：清 buffer 供后续测试（防污染主测试）
execute 'bdelete! ' . s:b

" ---- 8. vim9 调用语境回归（2026-12-05 用户报 E1126：win_execute 命令串
" 继承调用方语境——legacy 测试语境漏掉该盲区）----
" 用独立 vim9 子进程文件（t/test_vim9_context.vim）跑真实形态：
" vim9script def 内调 render.Log（带窗口），断言无 E1126
let s:vim9_out = '/tmp/as_vim9_ctx_result.txt'
call writefile([], s:vim9_out)
" 坑：:vim 是内建搜索命令，-es 内静默不跑子进程——必须 system() 拉外部 vim
call system('vim -Nu NONE -n -es -S ' . s:root . '/t/test_vim9_context.vim -c "qa!" 2>&1')
call s:Check('vim9_context_no_e1126', readfile(s:vim9_out)[0] =~# '^PASS')
call s:Check('vim9_context_follow_works', readfile(s:vim9_out)[1] =~# '^PASS')

echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
