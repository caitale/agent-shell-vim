" test_context.vim — 上下文注入 + 权限挂起态取消（add-context-and-cancel）
" 用法：vim -Nu NONE -n -es -S t/test_context.vim -c 'qa!'
" debug 落盘断言 wire 形状（resource 块 / text 包裹 / perm cancelled outcome）
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_context_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_context_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_context_result.txt')

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_ctx_reg.json'
let g:agent_shell_debug = '/tmp/as_ctx_debug.jsonl'
call delete(g:agent_shell_debug)
call agent_shell#sessions#ResetForTest()

AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功'
    break
  endif
endwhile

" ---- 素材：临时文件 + 预置 quickfix ----
call writefile(['line one', 'line two', 'line three'], '/tmp/as_ctx_sample.txt')
call writefile(['x', 'y'], '/tmp/as_ctx_sample2.txt')
call setqflist([{'bufnr': 0, 'lnum': 0, 'valid': 0, 'text': 'stale'},
      \ {'filename': '/tmp/as_ctx_sample.txt', 'lnum': 2, 'col': 1, 'type': 'E', 'text': 'undefined variable x'}])
" 让 quickfix 条目解析出 bufnr（getqflist 才带 bufnr 字段）
call getqflist()

" ---- 1. 注入文件（指定路径）----
AgentAddFile /tmp/as_ctx_sample.txt
let s:ctx = agent_shell#session#PendingContext()
call s:Check('add_file_content', len(s:ctx) == 1 && s:ctx[0].text ==# "line one\nline two\nline three")
call s:Check('add_file_uri_mime', s:ctx[0].uri ==# 'file:///tmp/as_ctx_sample.txt' && s:ctx[0].mime ==# 'text/plain')
call s:Check('add_file_label', s:ctx[0].label ==# 'as_ctx_sample.txt')
" 待发区渲染：标题 + 1 条目
call s:Check('ctx_block_rendered', s:Chat() =~# '\[CTX\] 待发上下文 1 项' && s:Chat() =~# '\[CTX\]   1\. as_ctx_sample\.txt')

" ---- 2. 非文件 buffer 无参注入 → 提示不加入 ----
" 当前窗口是 scratch（-es 启动态）：expand('%:p') 非文件
AgentAddFile
call s:Check('add_file_nonfile_rejected', len(agent_shell#session#PendingContext()) == 1)

" ---- 3. 诊断注入（buffer 模式——素材文件不在窗口里，按 filename 匹配的条目 bufnr 需 ≥0）----
" 先让文件进 buffer list 使 qf 条目有 bufnr
execute 'badd ' . '/tmp/as_ctx_sample.txt'
call setqflist([{'filename': '/tmp/as_ctx_sample.txt', 'lnum': 2, 'col': 1, 'type': 'E', 'text': 'undefined variable x'},
      \ {'filename': '/tmp/as_ctx_sample.txt', 'lnum': 3, 'col': 1, 'type': 'W', 'text': 'unused y'}])
let s:qf = getqflist()
let s:buf = s:qf[0].bufnr
" 直接调采集函数（命令层依赖窗口上下文，headless 显式传 buf）
let s:diag = agent_shell#context#CollectDiagnostic('buffer', s:buf, 0)
call s:Check('diag_buffer_format', s:diag.text =~# 'as_ctx_sample.txt:2: E: undefined variable x' && s:diag.text =~# ':3: W: unused y')
let s:diag_line = agent_shell#context#CollectDiagnostic('line', s:buf, 3)
call s:Check('diag_line_filter', s:diag_line.text =~# ':3: W: unused y' && s:diag_line.text !~# 'undefined variable')
" 无诊断
let s:none = agent_shell#context#CollectDiagnostic('line', s:buf, 99)
call s:Check('diag_none_empty', empty(s:none))

" ---- 4. 选区注入：设 '< '> 标记后采集 ----
execute 'buffer ' . s:buf
call setpos("'<", [0, 1, 1, 0])
call setpos("'>", [0, 2, 4, 0])
let s:sel = agent_shell#context#CollectSelection()
call s:Check('selection_text', s:sel.text ==# "line one\nline")
call s:Check('selection_label', s:sel.label ==# 'as_ctx_sample.txt:1-2')
" 无选区记录（新 buffer 无标记）
badd /tmp/as_ctx_sample2.txt
execute 'buffer ' . bufnr('/tmp/as_ctx_sample2.txt')
let s:sel_none = agent_shell#context#CollectSelection()
call s:Check('selection_none_rejected', empty(s:sel_none))

" ---- 4b. visual 模式调用命令（2026-12-08 实测踩坑回归）----
" visual 按 ':' 自动带 '<,'> 范围——命令未声明 -range 时 E481。
" 这是最真实的使用形态（visual 里按键映射），必须钉住
execute 'buffer ' . s:buf
try
  execute "'<,'>AgentAddSelection"
  call s:Check('visual_range_accepted', 1)
catch
  call s:Check('visual_range_accepted', 0)
endtry
call agent_shell#session#ClearContext()
try
  execute "'<,'>AgentAddDiagnostic"
  call s:Check('visual_range_diag_accepted', 1)
catch
  call s:Check('visual_range_diag_accepted', 0)
endtry
call agent_shell#session#ClearContext()
" 真实按键流的映射形态（visual 里按映射）由 t/test_ctx_mappings.vim 覆盖——
" 那边用 feedkeys(..., 'x') 触发。这里不用 :normal：它会把命令行里敲的字符
" 再过一遍映射，测不到真实路径（2026-12-08 实测：同一映射 :normal 失败、
" feedkeys 成功）。本处只钉「命令行 range 形态与显式标记形态结果一致」
call setpos("'<", [0, 2, 1, 0])
call setpos("'>", [0, 3, 2147483647, 0])
execute "'<,'>AgentAddSelection"
call s:Check('visual_range_label', map(agent_shell#session#PendingContext(), 'v:val.label') ==# ['as_ctx_sample.txt:2-3'])
call s:Check('visual_range_text', agent_shell#session#PendingContext()[0].text ==# "line two\nline three")
call agent_shell#session#ClearContext()

" ---- 4c. 当前 buffer 有未保存修改：注入 buffer 内容而非磁盘旧内容 ----
" 读磁盘会把已改掉的旧版本喂给 agent（误导）——须读 getbufline，标签标注未保存
execute 'buffer ' . s:buf
call setbufline(s:buf, 1, ['UNSAVED-EDIT'])
call s:Check('unsaved_buffer_injected', agent_shell#context#CollectFile('').text =~# '^UNSAVED-EDIT')
call s:Check('unsaved_buffer_labeled', agent_shell#context#CollectFile('').label =~# '（未保存）')
" 指定路径仍读磁盘（磁盘上是原文）
call s:Check('explicit_path_reads_disk', agent_shell#context#CollectFile('/tmp/as_ctx_sample.txt').text =~# '^line one')
call writefile(['line one', 'line two', 'line three'], '/tmp/as_ctx_sample.txt')
execute 'buffer! ' . s:buf
call setbufvar(s:buf, '&modified', 0)
call s:Check('saved_buffer_not_labeled', agent_shell#context#CollectFile('').label !~# '未保存')
" 4b 的 ClearContext 清掉了第 1 步注入的文件——恢复，保证第 5 步前置
" （待发区含 1 项 as_ctx_sample.txt，再加选区 = 2 项）
call agent_shell#session#AddContext(s:ctx[0])
call s:Check('ctx_restored_for_step5', len(agent_shell#session#PendingContext()) == 1)

" ---- 5. 待发区管理与重绘 ----
call agent_shell#session#AddContext(s:sel)
call s:Check('ctx_block_two_items', s:Chat() =~# '\[CTX\] 待发上下文 2 项' && s:Chat() =~# '\[CTX\]   2\. as_ctx_sample\.txt:1-2')
" 后续日志不顶走待发区（按标题重定位）
call agent_shell#render#Log('UI', 'ctx-probe-log')
call s:Check('ctx_block_survives_log', s:Chat() =~# 'ctx-probe-log' && s:Chat() =~# '\[CTX\] 待发上下文 2 项')
AgentContextRemove 1
call s:Check('ctx_remove_redraw', len(agent_shell#session#PendingContext()) == 1 && s:Chat() =~# '\[CTX\] 待发上下文 1 项' && s:Chat() !~# '1\. as_ctx_sample\.txt（file')
AgentContextClear
call s:Check('ctx_clear_removes_block', s:Chat() !~# '\[CTX\] 待发上下文')

" ---- 6. 携带形状（wire 断言）----
" text 模式（mock 不声明 embeddedContext → 默认 text）
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///tmp/as_ctx_sample.txt', 'mime': 'text/plain', 'text': 'CTXBODY', 'label': 'ctxwire.txt'})
call s:Check('mode_default_text', agent_shell#session#ContextModeName() ==# 'text')
AgentSend carry-probe
let s:d = localtime() + 6
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'Agent 请求权限'
    break
  endif
endwhile
let s:dbg = readfile(g:agent_shell_debug)
" 只取「我们发出的 prompt 请求」行——mock 回推的 user_message_chunk 也含
" 'carry-probe' 文本（回显），不过滤 method 会命中两行
let s:prompt_lines = filter(copy(s:dbg), 'v:val =~# "session/prompt" && v:val =~# "carry-probe"')
" 落盘是 JSON：换行编码为反斜杠+n 两个字符（JSON 字符串里的 \n），字面 stridx 匹配
call s:Check('wire_text_wrapped',
      \ len(s:prompt_lines) == 1
      \ && stridx(s:prompt_lines[0], '<attached:ctxwire.txt>\\nCTXBODY\\n</attached>') >= 0)
call s:Check('ctx_cleared_after_send', len(agent_shell#session#PendingContext()) == 0)
call s:Check('ctx_committed_log', s:Chat() =~# '上下文已携带 1 项：ctxwire.txt')

" ---- 7. 权限挂起态取消：perm 以 cancelled outcome 答复 + 轮次 cancelled ----
" （当前正停在权限请求上——第 6 步的 prompt 挂起中）
call s:Check('perm_pending_state', agent_shell#session#IsBusy() && s:Chat() =~# 'Agent 请求权限')
call delete(g:agent_shell_debug)
AgentCancel
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# '轮次已取消'
    break
  endif
endwhile
call s:Check('cancel_perm_turn_cancelled', s:Chat() =~# '轮次已取消 stopReason=cancelled' && !agent_shell#session#IsBusy())
call s:Check('cancel_perm_no_reject_text', s:Chat() !~# '权限被拒绝')
call s:Check('cancel_perm_hint', s:Chat() =~# '权限请求随取消一并撤销')
let s:dbg2 = readfile(g:agent_shell_debug)
" perm 答复形状：outcome.outcome=cancelled（规范 MUST）
let s:perm_lines = filter(copy(s:dbg2), 'v:val =~# "cancelled" && v:val =~# "\\v\"outcome\"\\s*:\\s*\\{"')
call s:Check('wire_perm_cancelled_outcome', len(s:perm_lines) >= 1)
let s:cancel_lines = filter(copy(s:dbg2), 'v:val =~# "session/cancel"')
call s:Check('wire_cancel_before_perm', len(s:cancel_lines) == 1 && index(s:dbg2, s:cancel_lines[0]) < index(s:dbg2, s:perm_lines[0]))

" ---- 8. 取消后再发一轮：正常 refusal 流不受影响（n 拒绝）----
AgentSend after-perm-cancel
let s:d = localtime() + 6
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'Agent 请求权限'
    break
  endif
endwhile
AgentPermReject
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'stopReason=refusal'
    break
  endif
endwhile
call s:Check('reject_flow_intact_after_cancel', s:Chat() =~# 'stopReason=refusal')

" ---- 9. steer none 拒绝：附件保留（评审 B1 核心修复——M5-a 遗留 bug 回归）----
let g:agent_shell_agents = {'mock': {'cmd': ['python3', 't/mock_agent.py'], 'steering': 'none'}}
" 等当前拒绝轮收尾后 agent 空闲；直接调 SteerText（preset 声明 none → 拒绝）
AgentStop
AgentStart
" 等握手完成用状态锚（SessionId() 从空变非空——Stop() 会清它）：文本锚会被 buffer
" 里上一轮的同名行污染（test_user_echo 的间歇红同根因，2026-12-16 实测）
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if agent_shell#session#Running() && agent_shell#session#SessionId() !=# ''
    break
  endif
endwhile
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///tmp/keep.txt', 'mime': 'text/plain', 'text': 'KEEP', 'label': 'keep.txt'})
call agent_shell#session#SteerText('steer-with-ctx')
call s:Check('steer_none_keeps_ctx', len(agent_shell#session#PendingContext()) == 1 && s:Chat() =~# '不支持转向')

" ---- 10. 队列满被拒：附件保留（复审 W3）----
" 制造 busy：发一条挂起权限的 prompt（等它真 busy）；再把队列填满
let g:agent_shell_queue_max = 1
AgentSend fill-queue-1
let s:d = localtime() + 6
while localtime() < s:d
  sleep 100m
  if agent_shell#session#IsBusy() && s:Chat() =~# 'fill-queue-1'
    break
  endif
endwhile
" busy 中注入附件 + q2 → 入队成功（占满唯一名额）→ 附件随 q2 提交清空
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///tmp/q2.txt', 'mime': 'text/plain', 'text': 'Q2', 'label': 'q2.txt'})
call agent_shell#session#SendPromptText('fill-queue-2')
call s:Check('queue_enqueue_commits_ctx', agent_shell#session#QueueDepth() == 1 && len(agent_shell#session#PendingContext()) == 0 && s:Chat() =~# '排队中（待发 1 条）（含附件 1 项）')
" 队满：注入 + q3 → 被拒 → 附件保留
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///tmp/keep.txt', 'mime': 'text/plain', 'text': 'KEEP', 'label': 'keep.txt'})
call agent_shell#session#SendPromptText('overflow-with-ctx')
call s:Check('queue_full_keeps_ctx', len(agent_shell#session#PendingContext()) == 1 && s:Chat() =~# '队列已满' && s:Chat() =~# '附件已保留在待发区')
call agent_shell#session#QueueClear()
AgentCancel
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if !agent_shell#session#IsBusy()
    break
  endif
endwhile
call agent_shell#session#ClearContext()
unlet g:agent_shell_queue_max

" ---- 11. 首探成功：Commit 发生（探测确认后才清槽）----
" 第 9 步 Start 时 preset 声明 steering:none 写入了 steer_mode——必须重启 agent
" 让它回到 unknown，才能走首探路径
unlet g:agent_shell_agents
AgentStop
AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# '── 新会话\|session 建立成功' && !agent_shell#session#IsBusy()
    " 新进程启动后的握手完成（上面的字符串在前文也出现过——再等一拍确保是新进程）
    sleep 300m
    break
  endif
endwhile
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///tmp/probe.txt', 'mime': 'text/plain', 'text': 'PROBE', 'label': 'probe.txt'})
" mock 默认 steering 返回 injected（首探成功路径）→ 确认后才 Commit
call agent_shell#session#SteerText('probe-steer')
" 首探发出后、响应前：槽应仍保留（发出时不 Commit——复审 FAIL 项的核心不变量）
call s:Check('probe_no_commit_on_send', len(agent_shell#session#PendingContext()) == 1)
let s:d = localtime() + 4
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# '已注入当前轮次\|已开启新轮次'
    break
  endif
endwhile
call s:Check('probe_success_commits', len(agent_shell#session#PendingContext()) == 0 && s:Chat() =~# '上下文已携带 1 项：probe.txt')

" ---- 12. embed 模式 wire：preset 显式声明 → resource 块 ----
let g:agent_shell_agents = {'mock': {'cmd': ['python3', 't/mock_agent.py'], 'context_mode': 'embed'}}
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///tmp/e.txt', 'mime': 'text/x-python', 'text': 'EMBEDBODY', 'label': 'e.py'})
call s:Check('mode_preset_embed', agent_shell#session#ContextModeName() ==# 'embed')
call delete(g:agent_shell_debug)
AgentSend embed-probe
let s:d = localtime() + 6
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'Agent 请求权限'
    break
  endif
endwhile
let s:dbg3 = readfile(g:agent_shell_debug)
let s:embed_lines = filter(copy(s:dbg3), 'v:val =~# "session/prompt" && v:val =~# "embed-probe"')
call s:Check('wire_embed_resource_block',
      \ len(s:embed_lines) == 1
      \ && stridx(s:embed_lines[0], '"type":"resource"') >= 0
      \ && stridx(s:embed_lines[0], '"uri":"file:///tmp/e.txt"') >= 0
      \ && stridx(s:embed_lines[0], '"mimeType":"text/x-python"') >= 0
      \ && stridx(s:embed_lines[0], 'EMBEDBODY') >= 0)
AgentCancel
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if !agent_shell#session#IsBusy()
    break
  endif
endwhile

" ---- 13. 会话切换：待发上下文清空 ----
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///tmp/s.txt', 'mime': 'text/plain', 'text': 'S', 'label': 's.txt'})
call s:Check('ctx_before_switch', len(agent_shell#session#PendingContext()) == 1)
call agent_shell#sessions#NewSession()
let s:d = localtime() + 4
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# '新会话\|会话已切换，待发上下文清空'
    break
  endif
endwhile
call s:Check('ctx_cleared_on_session_switch', len(agent_shell#session#PendingContext()) == 0)

" ---- 14. <C-c> 映射注册（normal 态；开窗后断言映射存在且 insert 态未映射）----
AgentOpen right
let s:w = bufwinnr(bufnr('agent-shell-chat'))
if s:w != -1
  call win_execute(win_getid(s:w), 'let g:as_cmap_n = maparg("<C-c>", "n")')
  call win_execute(win_getid(s:w), 'let g:as_cmap_i = maparg("<C-c>", "i")')
endif
call s:Check('cancel_map_normal', exists('g:as_cmap_n') && g:as_cmap_n =~# 'Cancel')
call s:Check('cancel_map_not_insert', exists('g:as_cmap_i') && g:as_cmap_i ==# '')
unlet! g:as_cmap_n g:as_cmap_i
unlet g:agent_shell_agents

AgentStop
call setqflist([])
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
