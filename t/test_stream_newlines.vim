" test_stream_newlines.vim — 流式续行的行号记账（fix-session-switch ④）
" 根因：StreamChunk 的续行 appendbufline(b, stream_lnum + i - 1, …) 与循环体内的
" stream_lnum += 1 重复计数——任何含 ≥2 个换行的 chunk，第三段起就落到分隔线之下。
" 与会话切换无关，被 pi 的历史回放（一次性推整段）暴露。
" 断言方式：Dispatch 直喂 update（不依赖 mock 的流式夹具），每一步后检查
"   ① 分隔线行原样（没有与正文粘连）
"   ② 分隔线之下没有非空内容
"   ③ SendInput 读到的输入区为空（锚点与真实分隔线一致的端到端证据）
" 用法：vim -Nu NONE -n -es -S t/test_stream_newlines.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_stream_nl_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_stream_nl_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_stream_nl_result.txt')

function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
" 「分隔线与正文粘连」的行数：含分隔线文本但不等于分隔线本身
function! s:Glued() abort
  return len(filter(copy(s:Lines()), 'stridx(v:val, "── input ──") >= 0 && v:val !=# "── input ──"'))
endfunction
" 分隔线之下的非空行数（分隔线必须原样存在才数得准）
function! s:BelowSep() abort
  let l:lines = s:Lines()
  let l:sep = index(l:lines, '── input ──')
  if l:sep < 0
    return -1
  endif
  return len(filter(copy(l:lines[l:sep + 1 :]), 'v:val !~# "^\\s*$"'))
endfunction
" 分隔线恰一条、原样、其下无非空
function! s:SepIntact() abort
  return len(filter(copy(s:Lines()), 'v:val ==# "── input ──"')) == 1
        \ && s:Glued() == 0 && s:BelowSep() == 0
endfunction
" 端到端：SendInput 读到的输入区为空 → 不发送、提示「输入区为空」
function! s:InputEmpty() abort
  let l:before = agent_shell#session#IsBusy()
  redir => l:m
  silent call agent_shell#render#SendInput()
  redir END
  return l:m =~# '输入区为空' && agent_shell#session#IsBusy() ==# l:before
endfunction
function! U(st, text) abort
  call agent_shell#session#Dispatch({'jsonrpc': '2.0', 'method': 'session/update',
        \ 'params': {'sessionId': s:sid, 'update': {'sessionUpdate': a:st, 'content': {'type': 'text', 'text': a:text}}}})
endfunction
" 计数断言的基础：含 needle 的行数
function! C(needle) abort
  return len(filter(copy(s:Lines()), 'stridx(v:val, a:needle) >= 0'))
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_stream_nl_reg.json'
call agent_shell#sessions#ResetForTest()

AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n") =~# 'session 建立成功'
    break
  endif
endwhile
call agent_shell#render#Open('bottom')
let s:sid = agent_shell#session#SessionId()
call s:Check('nl_precondition', s:SepIntact())

" ---- 1. 一条 chunk 含 3 个换行：四段各成一行，全在分隔线之上 ----
call U('agent_message_chunk', "A1\nA2\nA3\nA4")
call s:Check('stream_multi_newline_keeps_sep',
      \ s:SepIntact()
      \ && s:Lines()[index(s:Lines(), '[AI] A1') + 1] ==# 'A2'
      \ && s:Lines()[index(s:Lines(), '[AI] A1') + 2] ==# 'A3'
      \ && s:Lines()[index(s:Lines(), '[AI] A1') + 3] ==# 'A4')
call s:Check('stream_input_lnum_matches_real_sep_1', s:InputEmpty())

" ---- 2. 接续 + 中间空行 ----
call U('agent_message_chunk', "B1\n\nB3")
call s:Check('stream_blank_line_mid',
      \ s:SepIntact()
      \ && s:Lines()[index(s:Lines(), 'A4B1') + 1] ==# ''
      \ && s:Lines()[index(s:Lines(), 'A4B1') + 2] ==# 'B3')
call s:Check('stream_input_lnum_matches_real_sep_2', s:InputEmpty())

" ---- 3. 以换行结尾：多一个空续行，锚点不漂移 ----
call U('agent_message_chunk', "C1\n")
call s:Check('stream_trailing_newline',
      \ s:SepIntact() && C('B3C1') == 1)
call s:Check('stream_input_lnum_matches_real_sep_3', s:InputEmpty())

" ---- 4. 流式块被打断后重新开块（修复前的坏形状）----
" 块 1 开着（跨行，留一个待续空行）→ user_message_chunk 打断 → 三条含 ≥2 换行的
" agent 消息各开新块 → 迟到的实时 chunk 再开块。
" 修复前：第三段起落到分隔线之下，最后一条把分隔线压成「── input ──LIVE-3」
call U('agent_message_chunk', 'LIVE-1 ')
call U('agent_message_chunk', "LIVE-2\n")
for i in range(1, 3)
  call U('user_message_chunk', 'HIST-USER-' . i)
  call U('agent_message_chunk', "HIST-AI-" . i . " line1\nline2 of " . i . "\nline3 of " . i)
endfor
call U('agent_message_chunk', 'LIVE-3')
call s:Check('stream_interrupted_then_new_block', s:SepIntact())
" 每条历史消息的三段都在（修复前 line3 掉进输入区）
for i in range(1, 3)
  call s:Check('stream_interrupted_hist_' . i . '_intact',
        \ C('HIST-AI-' . i . ' line1') == 1
        \ && C('line2 of ' . i) == 1
        \ && C('line3 of ' . i) == 1)
endfor
call s:Check('stream_input_lnum_matches_real_sep_4', s:InputEmpty())

" ---- 5. 连续纯换行 ----
call U('agent_message_chunk', "\n\n")
call s:Check('stream_pure_newlines', s:SepIntact())
call s:Check('stream_input_lnum_matches_real_sep_5', s:InputEmpty())

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
