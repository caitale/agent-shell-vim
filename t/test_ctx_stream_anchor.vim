" test_ctx_stream_anchor.vim — 待发区高度变化后，流式块 / 工具块的行号锚同步（fix-busy-and-ctx-anchors B）
" 根因：ContextChanged 原地替换 [CTX] 块时只调 input_lnum；render.vim 还有两个行号锚
"       （stream_lnum 流式块、tool_blocks 各工具块摘要行）在块上方增删行时会失步。
"       - 流式块：后续 chunk 追加到错误的行（变矮时直接写到分隔线上）
"       - 工具块：tool_call_update 按旧行号 setbufline，覆盖别的行（实测覆盖了一条附件条目）
" 断言方式：Dispatch 直喂 update（不走 mock 的流式夹具）。每步后检查
"   ① 分隔线恰一条、原样、其下无非空（SepIntact）
"   ② 后续 chunk 与流式块首行特征在同一行（stream_lnum 指对了）
"   ③ 工具块：摘要行已更新、旧状态行消失、附件条目还在（没被覆盖）
" 含两个对照（情形 4、5）——证明修法没有过度修正：待发区**下方**的插入不移动已有的块。
" 用法：vim -Nu NONE -n -es -S t/test_ctx_stream_anchor.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_ctx_anchor_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_ctx_anchor_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_ctx_anchor_result.txt')

function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
function! s:SepIntact() abort
  let l:lines = s:Lines()
  if len(filter(copy(l:lines), 'v:val ==# "── input ──"')) != 1
    return 0
  endif
  if len(filter(copy(l:lines), 'stridx(v:val, "── input ──") >= 0 && v:val !=# "── input ──"')) > 0
    return 0
  endif
  let l:sep = index(l:lines, '── input ──')
  return len(filter(copy(l:lines[l:sep + 1 :]), 'v:val !~# "^\\s*$"')) == 0
endfunction
" 「首行特征」与「后续特征」出现在同一行 = stream_lnum 指对了
function! s:SameRow(head, tail) abort
  return len(filter(copy(s:Lines()), 'stridx(v:val, a:head) >= 0 && stridx(v:val, a:tail) >= 0')) == 1
endfunction
function! s:Hits(needle) abort
  return len(filter(copy(s:Lines()), 'stridx(v:val, a:needle) >= 0'))
endfunction
" **必须包 try/catch**（评审 W4）：修前的情形 3（清空）会让 stream_lnum 越过文件尾，
" getbufline(b, lnum, lnum)[0] 抛 E684。生产路径有 OnLine 的 try/catch 兜着（表现为
" 该 chunk 静默丢失），测试里不包的话异常会中止脚本、跳过后面的对照——突变验证时
" 会误以为对照也红了
function! D(upd) abort
  try
    call agent_shell#session#Dispatch({'jsonrpc': '2.0', 'method': 'session/update',
          \ 'params': {'sessionId': s:sid, 'update': a:upd}})
  catch
    let s:swallowed += 1
  endtry
endfunction
function! U(text) abort
  call D({'sessionUpdate': 'agent_message_chunk', 'content': {'type': 'text', 'text': a:text}})
endfunction
function! CX(label) abort
  call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///' .. a:label, 'mime': 'text/plain', 'text': 'XXXX', 'label': a:label})
endfunction
" 组间独立：清待发区、收流式块、清空历史区（分隔线之上的全部行）
function! Reset() abort
  call agent_shell#session#ClearContext()
  call agent_shell#render#EndStream()
  let l:lines = s:Lines()
  let l:sep = index(l:lines, '── input ──')
  if l:sep > 0
    call deletebufline(bufnr('agent-shell-chat'), 1, l:sep)
  endif
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_ctx_anchor_reg.json'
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
let s:swallowed = 0

" ---- 情形 1：变矮（移除 1 项）——修前最严重：后续输出写到分隔线上 ----
call Reset()
call CX('a1.txt')
call CX('b1.txt')
call U('S1-open ')
call agent_shell#session#RemoveContext(1)
call U('T1')
call s:Check('ctx_shrink_keeps_anchor', s:SepIntact() && s:SameRow('S1-open', 'T1'))

" ---- 情形 2：变高（加 1 项）----
call Reset()
call CX('a2.txt')
call U('S2-open ')
call CX('b2.txt')
call U('T2')
call s:Check('ctx_grow_keeps_anchor', s:SepIntact() && s:SameRow('S2-open', 'T2'))

" ---- 情形 3：清空（3 → 0，偏移最大）----
call Reset()
call CX('a3.txt')
call CX('b3.txt')
call CX('c3.txt')
call U('S3-open ')
call agent_shell#session#ClearContext()
call U('T3')
call s:Check('ctx_clear_keeps_anchor', s:SepIntact() && s:SameRow('S3-open', 'T3'))

" ---- 情形 4（对照）：Log 在流式块**下方**插——本来就安全，证明没被改坏 ----
" 注意函数名要带全 agent_shell# 前缀：曾误写成 render#Log → E117。顶层出错在 -es
" 下不中止脚本，断言照常「通过」（没插成日志，流式块自己续上了）——空真，只有
" 退出码记了一笔 1。全 PASS 但 exit≠0 必须查
call Reset()
call U('S4-open ')
call agent_shell#render#Log('UI', 'a-log-line-below-the-stream-block')
call s:Check('log_actually_inserted', s:Hits('a-log-line-below-the-stream-block') == 1)
call U('T4')
call s:Check('log_below_stream_is_safe', s:SepIntact() && s:SameRow('S4-open', 'T4'))

" ---- 情形 5（对照）：[CTX] 块在流式块**下方**时增删——本来就安全 ----
call Reset()
call U('S5-open ')
call CX('a5.txt')
call CX('b5.txt')
call agent_shell#session#RemoveContext(1)
call U('T5')
call s:Check('ctx_below_stream_is_safe', s:SepIntact() && s:SameRow('S5-open', 'T5'))

" ---- 情形 6：工具块——修前 tool_call_update 覆盖了一条附件条目 ----
call Reset()
call CX('a6.txt')
call D({'sessionUpdate': 'tool_call', 'toolCallId': 'call_anchor_6', 'title': 'Edit', 'status': 'pending', 'kind': 'edit', 'content': [], 'locations': []})
call s:Check('tool_block_rendered', s:Hits('TOOL Edit: pending') == 1)
call CX('b6.txt')   " [CTX] 在工具块上方变高 1 行
call D({'sessionUpdate': 'tool_call_update', 'toolCallId': 'call_anchor_6', 'title': 'Edit x6.txt', 'status': 'completed'})
" 三条：摘要行已更新 / 旧状态行消失 / 附件条目还在
call s:Check('tool_block_keeps_anchor',
      \ s:Hits('TOOL Edit x6.txt: completed') == 1
      \ && s:Hits('TOOL Edit: pending') == 0
      \ && s:Hits('[CTX]   2. b6.txt') == 1)
" 分隔线也完好（工具块在 [CTX] 下方，变高时整体下移）
call s:Check('tool_block_sep_intact', s:SepIntact())

" 修后不应该有任何 chunk 被异常吞掉（修前情形 3 会抛 E684）
call s:Check('no_chunk_swallowed', s:swallowed == 0)

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
