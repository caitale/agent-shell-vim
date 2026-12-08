" test_ctx_mappings.vim — 上下文命令的映射形态（真实按键流）
" 背景：2026-12-08 用户问「这几个命令都可以做成 mapping 吧」。实测发现
"   1) :AgentAddSelection 未声明 -range 时在 visual 里 E481（已修）；
"   2) 用 :normal 触发映射是**不可靠的探针**——它会把命令行里敲的字符
"      再过一遍映射，测到的不是真实路径。本文件统一用 feedkeys(..., 'x')，
"      且 feedkeys 与结果读取必须拆到不同脚本行（'x' 的映射执行推迟到
"      所在脚本行结束之后，同一行里立刻读到的是执行前状态）。
" 3) 诊断映射在 visual 里「只取光标停的那一行」，不是整个选区——这是
"    用户最容易误解的语义，钉住以防被悄悄改掉。
" 用法：vim -Nu NONE -n -es -S t/test_ctx_mappings.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_ctx_map_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_ctx_map_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_ctx_map_result.txt')

function! s:Labels() abort
  return map(copy(agent_shell#session#PendingContext()), 'v:val.label')
endfunction
function! s:LastText() abort
  let l:c = agent_shell#session#PendingContext()
  return empty(l:c) ? '' : l:c[-1].text
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:mapleader = ' '
let g:agent_shell_registry_path = '/tmp/as_ctx_map_reg.json'
call agent_shell#sessions#ResetForTest()

call writefile(['line one', 'line two', 'line three'], '/tmp/as_ctx_map.txt')
execute 'edit! /tmp/as_ctx_map.txt'

xnoremap <silent> <leader>as :AgentAddSelection<CR>
xnoremap <silent> <leader>aS :<C-u>AgentAddSelection<CR>
nnoremap <silent> <leader>af :AgentAddFile<CR>
nnoremap <silent> <leader>ad :AgentAddDiagnostic<CR>
nnoremap <silent> <leader>aD :AgentAddDiagnostic buffer<CR>
xnoremap <silent> <leader>vd :AgentAddDiagnostic<CR>
nnoremap <silent> <leader>ar :AgentContextRemove 1<CR>
nnoremap <silent> <leader>ac :AgentContextClear<CR>

" ---- 1. 选区映射：行选 / 带 <C-u> / 字符选 ----
call feedkeys("ggVj\<Space>as", 'x')
call s:Check('map_sel_lines', s:Labels() ==# ['as_ctx_map.txt:1-2'] && s:LastText() ==# "line one\nline two")
call agent_shell#session#ClearContext()

call feedkeys("jVj\<Space>aS", 'x')
call s:Check('map_sel_lines_ctrl_u', s:Labels() ==# ['as_ctx_map.txt:2-3'])
call agent_shell#session#ClearContext()

call feedkeys("/three\<CR>viw\<Space>as", 'x')
call s:Check('map_sel_chars', s:Labels() ==# ['as_ctx_map.txt:3-3'] && s:LastText() ==# 'three')
call agent_shell#session#ClearContext()

" ---- 2. 文件映射（normal）----
call feedkeys("\<Space>af", 'x')
call s:Check('map_file_normal', s:Labels() ==# ['as_ctx_map.txt'] && s:LastText() ==# "line one\nline two\nline three")
call agent_shell#session#ClearContext()

" ---- 3. 诊断映射 ----
call setqflist([
      \ {'filename': '/tmp/as_ctx_map.txt', 'lnum': 2, 'col': 1, 'type': 'E', 'text': 'E-on-2'},
      \ {'filename': '/tmp/as_ctx_map.txt', 'lnum': 3, 'col': 1, 'type': 'W', 'text': 'W-on-3'}])

" normal：光标行模式只取光标所在行
call feedkeys("2G\<Space>ad", 'x')
call s:Check('map_diag_cursor_line', s:LastText() =~# ':2: E: E-on-2' && s:LastText() !~# 'W-on-3')
call agent_shell#session#ClearContext()

" normal：buffer 模式取整个文件（光标在无诊断的第 1 行也拿得到）
call feedkeys("gg\<Space>aD", 'x')
call s:Check('map_diag_buffer', s:LastText() =~# ':2: E: E-on-2' && s:LastText() =~# ':3: W: W-on-3')
call agent_shell#session#ClearContext()

" visual：能用，但「只取光标停的那一行」——不是整个选区（易误解，钉住）
call feedkeys("2GVj\<Space>vd", 'x')
call s:Check('map_diag_visual_cursor_line_only', s:LastText() =~# ':2: E: E-on-2' && s:LastText() !~# 'W-on-3')
call agent_shell#session#ClearContext()

" ---- 4. 待发区管理映射 ----
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///a', 'mime': 'text/plain', 'text': 'A', 'label': 'a.txt'})
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///b', 'mime': 'text/plain', 'text': 'B', 'label': 'b.txt'})
call feedkeys("\<Space>ar", 'x')
call s:Check('map_remove_first', s:Labels() ==# ['b.txt'])
call feedkeys("\<Space>ac", 'x')
call s:Check('map_clear', s:Labels() ==# [])

" ---- 5. 取消映射：只注册在聊天窗 normal 态 ----
" insert 态与代码窗口都保持 <C-c> 的原生语义。
" 注意当前窗口：AgentOpen 后光标停在聊天窗——读「代码窗口的映射」必须显式切回
let s:code_win = win_getid()
call setqflist([])
AgentOpen right
let s:cw = bufwinnr('agent-shell-chat')
if s:cw != -1
  call win_execute(win_getid(s:cw), 'let g:as_map_n = maparg("<C-c>", "n")')
  call win_execute(win_getid(s:cw), 'let g:as_map_i = maparg("<C-c>", "i")')
endif
call s:Check('map_cancel_chat_normal', exists('g:as_map_n') && g:as_map_n =~# 'Cancel')
call s:Check('map_cancel_not_in_insert', exists('g:as_map_i') && g:as_map_i ==# '')
unlet! g:as_map_n g:as_map_i
" 切回代码窗口后，<C-c> 在这里没有映射
noautocmd execute win_id2win(s:code_win) . 'wincmd w'
call s:Check('map_back_in_code_window', win_getid() == s:code_win)
call s:Check('map_cancel_not_in_code_window', maparg('<C-c>', 'n') ==# '')

" ---- 6. 映射形态与命令行形态结果一致（映射没有悄悄改变语义）----
" 此时已在代码窗口（上一步切回）
call agent_shell#session#ClearContext()
execute "normal! ggVj\<Esc>"
execute "'<,'>AgentAddSelection"
let s:via_cmd = s:LastText()
call agent_shell#session#ClearContext()
call feedkeys("ggVj\<Space>as", 'x')
call s:Check('map_matches_command_form', s:via_cmd ==# "line one\nline two" && s:LastText() ==# s:via_cmd)

call setqflist([])
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
