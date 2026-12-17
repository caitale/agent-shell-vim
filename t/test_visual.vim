" test_visual.vim — 视觉分层（visual-hierarchy）
" A. 语义着色（需真实窗口：synID 在窗口上下文里求值）
" C. 计划多行 / 代码块缩进（纯 render.Update 回放，不需 agent）
" 用法：vim -Nu NONE -n -es -S t/test_visual.vim -c 'qa!'
" 轮次分隔（需 mock）在 t/test_visual_turn.vim
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_visual_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_visual_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_visual_result.txt')

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root .. '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_visual_reg.json'
call agent_shell#sessions#ResetForTest()

let s:b = 0
let s:wid = 0

" 把若干行写进历史区（分隔线之上），返回首行行号
" 把若干行写进历史区（分隔线之上），返回首行的 1 基行号。
" index() 是 0 基：分隔线的 1 基行号是 index+1；appendbufline(b, index, …) 插在
" 「第 index 行」之后 → 新首行就是 index+1
function! s:Put(lines) abort
  let l:sep = index(getbufline(s:b, 1, '$'), '── input ──')
  call appendbufline(s:b, l:sep, a:lines)
  return l:sep + 1
endfunction

" synID 必须在窗口上下文里求值；win_execute 只能执行命令 → 经 buf 变量回读。
" **先从第 1 行预热**：-es headless 下 syntax 是惰性同步的——直接跳到中间某行 synID()，
" Vim 从缓冲区末尾倒着找同步点、找不到有效的就返回 0（读到 NONE）。先对第 1 行调一次
" synID 会触发从头同步，之后再读目标行才是真值（实现期实测；探针里能一次读到，是因为
" Dump 循环从 L01 开始逐行读、已经预热过）
function! s:SynName(lnum, ...) abort
  let l:col = a:0 > 0 ? a:1 : 1
  call win_execute(s:wid, 'call setbufvar(bufnr(), "as_syn", synID(' . a:lnum . ',' . l:col . ',1))')
  let l:id = getbufvar(s:b, 'as_syn')
  call setbufvar(s:b, 'as_syn', '')
  return l:id == 0 ? 'NONE' : synIDattr(l:id, 'name')
endfunction

" 窗口上下文里执行命令并取回它的输出
function! s:WinOut(cmd) abort
  call win_execute(s:wid, 'call setbufvar(bufnr(), "as_out", execute("' . substitute(a:cmd, '"', '\\"', 'g') . '"))')
  let l:out = getbufvar(s:b, 'as_out')
  call setbufvar(s:b, 'as_out', '')
  return l:out
endfunction

function! s:Lines() abort
  return getbufline(s:b, 1, '$')
endfunction

" 重置：清空历史区、保留窗口与 syntax。不要 bdelete!——它把当前窗口的 buffer 删了，
" -es 下后续脚本直接中断（exit=1），第二轮起全部读成 NONE
function! s:ResetChat() abort
  call agent_shell#render#EndTurn()
  if s:b == 0 || !bufexists(s:b)
    call agent_shell#render#Log('ACP', 'warm')
    let s:b = bufnr('agent-shell-chat')
  endif
  let l:sep = index(getbufline(s:b, 1, '$'), '── input ──')
  if l:sep > 0
    call deletebufline(s:b, 1, l:sep)
  endif
  call agent_shell#render#Open('right')
  " 窗口 ID 每次刷新：Open 可能新开窗口（bufwinnr 为 -1 时）——旧 wid 上 win_execute
  " 是静默 no-op，getbufvar 读到的是陈旧值（全是 NONE 的假象）
  let s:wid = win_getid(bufwinnr(s:b))
endfunction

" 模拟旧版本留下的 match（本 change 把 AgentShellAI 从 match 改成了 region）
function! s:SeedOldMatch() abort
  call win_execute(s:wid, 'syntax match AgentShellAI "^\[AI]"')
endfunction

" ================= A. 语义着色 =================
call s:ResetChat()
call s:Check('visual_window_open', s:wid != 0 && bufwinnr(s:b) != -1)

" ---- A1. 续行与首行同色；在 [ACP] 断开 ----
let s:l = s:Put(['[AI] head', 'cont1', 'cont2', 'cont3', '[ACP] x'])
call s:Check('visual_ai_continuation_colored',
      \ s:SynName(s:l) ==# 'AgentShellAI'
      \ && s:SynName(s:l + 1) ==# 'AgentShellAI'
      \ && s:SynName(s:l + 2, 3) ==# 'AgentShellAI'
      \ && s:SynName(s:l + 3, 5) ==# 'AgentShellAI'
      \ && s:SynName(s:l + 4) ==# 'AgentShellACP')

" ---- A2. 直接是分隔线 → 断开 ----
let s:l = s:Put(['[AI] before-sep'])
let s:sep = index(s:Lines(), '── input ──') + 1
call s:Check('visual_ai_region_ends_at_separator',
      \ s:SynName(s:sep) ==# 'AgentShellSep' && s:SynName(s:sep) !=# 'AgentShellAI')

" ---- A3. 工具块：摘要行 / 闭合行都不是 AI；摘要行有着色 ----
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'tool_call', 'toolCallId': 'tc1', 'title': 'grep', 'status': 'completed', 'content': {'text': '3 matches'}})
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': 'after tool\ncont'}})
let s:L = s:Lines()
let s:t = index(s:L, '▸ TOOL grep: completed «as»1') + 1
call s:Check('visual_ai_region_ends_at_tool',
      \ s:t > 0 && s:SynName(s:t) !=# 'AgentShellAI'
      \ && s:SynName(s:t + 2) !=# 'AgentShellAI')
call s:Check('visual_tool_line_colored', s:t > 0 && s:SynName(s:t) ==# 'AgentShellTOOL')
" 回答紧挨在工具块之后：[AI] 行自己仍是 AI（region 从它起跑）
call s:Check('visual_ai_after_tool_colored', s:SynName(s:t + 3) ==# 'AgentShellAI')

" ---- A4. 17 种级别每行首列都非空、非 Normal ----
call s:ResetChat()
let s:levels = agent_shell#render#LevelNames()
call s:Check('visual_level_table_has_17', len(s:levels) == 17)
let s:rows = []
for s:k in s:levels
  call add(s:rows, '[' . s:k . '] probe-' . s:k)
endfor
let s:l = s:Put(s:rows)
let s:all_colored = 1
for s:i in range(len(s:levels))
  let s:n = s:SynName(s:l + s:i)
  if s:n ==# 'NONE' || s:n ==# 'Normal'
    let s:all_colored = 0
  endif
endfor
call s:Check('visual_every_level_colored', s:all_colored)
" 每个级别行是它自己的组（不串组）
let s:own = 1
for s:i in range(len(s:levels))
  if s:SynName(s:l + s:i) !=# 'AgentShell' . s:levels[s:i]
    let s:own = 0
  endif
endfor
call s:Check('visual_every_level_own_group', s:own)

" ---- A5. 每个边界之后跟回答：回答不漏到边界行；边界的下一行不被上一段吞 ----
" 每个边界行都必须**紧跟在一个开着的 AI region 之后**——end 清单漏项只在这种形态下
" 暴露（第一个边界若前面没有 region，漏了也看不出：突变验证实测）。所以开头先放
" 一段引导回答，让边界 i 的上方永远是边界 i-1 那组的 "cont"
call s:ResetChat()
" 输入区分隔线不在这里测（它就在插入点、A2 已覆盖）；其余边界逐个紧跟在开着的 region 之后
let s:bounds = filter(agent_shell#render#BoundaryLines(), 'v:val !=# "── input ──"')
let s:rows = ['[AI] lead', 'cont']
for s:bd in s:bounds
  " 轮次分隔线必须独占整行；其余边界行带个后缀
  if s:bd ==# '──────'
    call add(s:rows, s:bd)
  else
    call add(s:rows, s:bd . ' B')
  endif
  call add(s:rows, '[AI] a')
  call add(s:rows, 'cont')
endfor
let s:l = s:Put(s:rows)
" 行布局：L0=[AI] lead, L1=cont, 然后每个边界 3 行：边界 / [AI] a / cont
let s:lead = 2
let s:no_leak = 1
let s:detail = ''
let s:stride = 3
for s:i in range(len(s:bounds))
  let s:bl = s:l + s:lead + s:i * s:stride   " 边界行
  let s:al = s:bl + 1                        " [AI] 行
  let s:cl = s:bl + 2                        " 续行
  let s:an = s:SynName(s:al)
  let s:cn = s:SynName(s:cl)
  let s:bn = s:SynName(s:bl)
  " 边界行的上一行（上一组的 cont）必须是 AI；边界行自己不是 AI
  if s:an !=# 'AgentShellAI' || s:cn !=# 'AgentShellAI' || s:bn ==# 'AgentShellAI' || s:SynName(s:bl - 1) !=# 'AgentShellAI'
    let s:no_leak = 0
    let s:detail .= ' [' . s:bounds[s:i] . ': above=' . s:SynName(s:bl - 1) . ' b=' . s:bn . ' a=' . s:an . ' c=' . s:cn . ']'
  endif
endfor
" 第一个边界的上方是引导回答的 cont
call s:Check('visual_level_then_ai_no_leak' . s:detail,
      \ s:no_leak && s:SynName(s:l + 1) ==# 'AgentShellAI')
" 两条分隔线独占整行时也要断
let s:l = s:Put(['[AI] x', 'cont', '──────', 'after'])
call s:Check('visual_turn_sep_breaks_region',
      \ s:SynName(s:l + 2) ==# 'AgentShellTurnSep' && s:SynName(s:l + 3) !=# 'AgentShellAI')

" ---- A6. 思考行：合成顺序（钉 start 排除） ----
call s:ResetChat()
let s:l = s:Put(['[AI] …（思考中）', 'plain cont', '[AI] answer', 'ans cont'])
call s:Check('visual_think_line_excluded_from_region',
      \ s:SynName(s:l) !=# 'AgentShellAI'
      \ && s:SynName(s:l + 1) !=# 'AgentShellAI'
      \ && s:SynName(s:l + 2) ==# 'AgentShellAI'
      \ && s:SynName(s:l + 3) ==# 'AgentShellAI')

" ---- A7. 思考行：真实到达顺序（回答续行 → 思考行 → 后续续行） ----
" agent_thought_chunk 走 Log('AI') 不调 EndStream——插在开着的流式块之上
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "line-1\nline-2\n"}})
call agent_shell#render#Update({'sessionUpdate': 'agent_thought_chunk', 'content': {'text': 'hmm'}})
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "line-3\n"}})
call agent_shell#render#EndTurn()
let s:L = s:Lines()
" 真实布局（探针实证）：line-1 / line-2 / line-3 / （尾空段产生的空行）/ [AI] …（思考中）
" 思考行插在分隔线之前、开着的流式块之下；后续 chunk 续到旧块末行（不另开 [AI] 块）
let s:th = index(s:L, '[AI] …（思考中）') + 1
call s:Check('visual_think_mid_answer_order', s:th > 2 && s:L[s:th - 3] ==# 'line-3')
call s:Check('visual_think_mid_answer',
      \ s:SynName(s:th) ==# 'AgentShellThink'
      \ && s:SynName(s:th - 3) ==# 'AgentShellAI'
      \ && s:SynName(s:th - 4) ==# 'AgentShellAI')

" ---- A8. 重复开窗不残留旧语法 ----
" 风险的真实形态（探针实证）：**region 先、match 后**——此时 match 抢走首列、region 的
" 续行染色丢失（续行读 NONE）。反过来 match 先、region 后则 region 正常工作。
" 所以构造：Open（建 region）→ 手动加旧 match（模拟旧版本 / 用户手动的残留）→ 再 Open。
" 不清的话 match 留下，续行会丢色——突变 ⑦（去掉 ClearOwnSyntax）必须红在这里
call s:ResetChat()
call agent_shell#render#Open('right')
call s:SeedOldMatch()
call agent_shell#render#Open('right')
let s:sl = s:WinOut('silent syntax list AgentShellAI')
" 「xxx match /^\[AI]/」是旧 match 的行；新定义只有 start= / end=
let s:old_match = len(filter(split(s:sl, "\n"), 'v:val =~# ''xxx match /\^\\[AI\]/$'''))
let s:defs = len(filter(split(s:sl, "\n"), 'v:val =~# ''^AgentShellAI'''))
call s:Check('visual_reopen_clears_syntax', s:defs == 1 && s:old_match == 0 && s:sl =~# 'start=')
call s:ResetChat()
let s:l = s:Put(['[AI] head', 'cont', '[ACP] x'])
call s:Check('visual_reopen_region_works',
      \ s:SynName(s:l) ==# 'AgentShellAI'
      \ && s:SynName(s:l + 1) ==# 'AgentShellAI'
      \ && s:SynName(s:l + 2) ==# 'AgentShellACP')

" ---- A9. 折叠标记 conceal ----
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'tool_call', 'toolCallId': 'tc2', 'title': 't', 'status': 'completed'})
let s:L = s:Lines()
let s:t = index(s:L, '▸ TOOL t: completed «as»1') + 1
let s:line = s:L[s:t - 1]
let s:c = stridx(s:line, '«as»') + 1
call s:Check('visual_fold_marker_synid', s:c > 0 && s:SynName(s:t, s:c) ==# 'AgentShellFold')
let s:slf = s:WinOut('silent syntax list AgentShellFold')
call s:Check('visual_fold_marker_conceal_declared', s:slf =~# 'conceal')
call s:Check('visual_fold_conceallevel_2', trim(s:WinOut('echo &l:conceallevel')) ==# '2')
" 独占的闭合标记行也命中 Fold
let s:close = index(s:L, '«/as»') + 1
call s:Check('visual_fold_close_line', s:close > 0 && s:SynName(s:close) ==# 'AgentShellFold')
" buffer 文本里标记仍在
call s:Check('visual_fold_marker_text_kept', s:L[s:t - 1] =~# '«as»1' && s:L[s:close - 1] ==# '«/as»')

" ================= C. 计划与代码块 =================
call s:ResetChat()

" ---- C1. plan 两条 → 恰两行 ----
call agent_shell#render#Update({'sessionUpdate': 'plan', 'entries': [
      \ {'content': '解析请求', 'status': 'completed'},
      \ {'content': '调用工具', 'status': 'in_progress'},
      \ {'content': '第三步', 'status': 'pending'}]})
let s:L = s:Lines()
call s:Check('visual_plan_all_entries',
      \ len(filter(copy(s:L), 'v:val =~# ''^\[PLAN\] ✔ ''')) == 1
      \ && len(filter(copy(s:L), 'v:val ==# ''      ▶ 调用工具''')) == 1
      \ && len(filter(copy(s:L), 'v:val ==# ''      ○ 第三步''')) == 1
      \ && len(filter(copy(s:L), 'v:val =~# ''^\[PLAN\]''')) == 1)
let s:p = index(s:L, '[PLAN] ✔ 解析请求') + 1
call s:Check('visual_plan_shape', s:p > 0 && s:L[s:p] ==# '      ▶ 调用工具' && s:L[s:p + 1] ==# '      ○ 第三步')
call s:Check('visual_plan_colored', s:SynName(s:p) ==# 'AgentShellPLAN')
" 首行形态 [PLAN] ✔ —— mark 之前是空格；首行的 ✔ 在第 8 列，续行的 ▶ 在第 7 列——都是对齐的
" （"[PLAN] " 7 字符 + mark；续行 6 空格 + mark）→ 视觉上 mark 差一列？核对：[PLAN]␣ = 7 字符，
" 续行 6 空格 = 6 字符。要让 mark 对齐，续行应是 7 个空格。这里先钉住当前形态，再决定。

" ---- C2. 围栏在首行、跨 chunk ----
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': '```'}})
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "python\nprint(1)\n```\nafter\n"}})
call agent_shell#render#EndTurn()
let s:L = s:Lines()
let s:f = index(s:L, '[AI] ```python') + 1
" 代码行按文本定位，不做行号算术（ResetChat 后首行位置随残留而变）
let s:c = index(s:L, '│ print(1)') + 1
call s:Check('visual_code_fence_first_line_shape', s:f > 0 && s:L[s:f - 1] ==# '[AI] ```python')
call s:Check('visual_code_fence_code_line', s:c > 0 && s:L[s:c - 1] ==# '│ print(1)')
call s:Check('visual_code_fence_close_line', s:L[s:c] ==# '```')
call s:Check('visual_code_fence_after_plain', s:L[s:c + 1] ==# 'after')
" 代码行在窗口里是 Code 组；围栏行与 after 不是
call s:Check('visual_code_line_colored', s:c > 0 && s:SynName(s:c) ==# 'AgentShellCode')
call s:Check('visual_code_fence_not_code', s:SynName(s:f) !=# 'AgentShellCode' && s:SynName(s:c + 1) !=# 'AgentShellCode')

" ---- C3. 首行就是代码（新块首行 [AI] │ …） ----
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "```\nx\n```\n"}})
call agent_shell#render#EndTurn()
let s:L = s:Lines()
let s:f = index(s:L, '[AI] ```') + 1
call s:Check('visual_code_fence_bare_open', s:f > 0 && s:L[s:f - 1] ==# '[AI] ```' && s:L[s:f] ==# '│ x' && s:L[s:f + 1] ==# '```')
" 裸开围栏后的 x 是续行形态 │ x（不带 [AI]）= s:f + 1；围栏行自己不是 Code
call s:Check('visual_code_head_colored', s:f > 0 && s:SynName(s:f + 1) ==# 'AgentShellCode' && s:SynName(s:f) !=# 'AgentShellCode')

" ---- C3b. 围栏内的空行（split 保留尾空段产生的）也带前缀 ----
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "```\na\n\n```\n"}})
call agent_shell#render#EndTurn()
let s:L = s:Lines()
call s:Check('visual_code_blank_line_prefixed', index(s:L, '│ ') > 0)

" ---- C4. 末行悬空：围栏内最后一行**不带换行**就结束 ----
" chunk 不以 \n 结尾（真实 claude 的合并整条消息常这样）：last 永远等不到「下一个 chunk
" 带来换行」去回填——只能靠 EndStream() 里的补回填。带尾换行的写法走的是正常路径，
" 钉不住悬空（突变 ⑧ 实测）
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "```\nlast"}})
call s:Check('visual_code_pend_before_end', index(s:Lines(), '│ last') == -1)
call agent_shell#render#EndTurn()
let s:L = s:Lines()
call s:Check('visual_code_fence_unterminated_last_line', index(s:L, '│ last') > 0 && index(s:L, 'last') == -1)
" 下一轮普通行不带前缀（新块的普通行带 [AI] 前缀）
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "plain\n"}})
call agent_shell#render#EndTurn()
call s:Check('visual_code_fence_reset_on_turn_end',
      \ index(s:Lines(), '[AI] plain') > 0
      \ && index(s:Lines(), '[AI] │ plain') == -1
      \ && index(s:Lines(), '│ plain') == -1)
" 悬空路径的对照：同样的无尾换行 chunk，若 EndTurn 不补回填，last 会裸着
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "```\n"}})
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "tail-no-newline"}})
call agent_shell#render#EndTurn()
call s:Check('visual_code_pend_second_chunk', index(s:Lines(), '│ tail-no-newline') > 0)

" ---- C5. 围栏开着时被打断（usage_update）——状态跨块保留 ----
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "intro\n```python\nprint(1)\n"}})
call agent_shell#render#Update({'sessionUpdate': 'usage_update', 'usage': {'inputTokens': 1, 'outputTokens': 2}})
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "print(2)\n```\nafter\n"}})
call agent_shell#render#EndTurn()
let s:L = s:Lines()
call s:Check('visual_code_fence_survives_interrupt',
      \ index(s:L, '│ print(1)') > 0
      \ && index(s:L, '[AI] │ print(2)') > 0
      \ && index(s:L, '│ after') == -1
      \ && len(filter(copy(s:L), 'v:val ==# "```"')) == 1)
call s:Check('visual_interrupt_keeps_usage_line', index(s:L, '[USE] in=1 out=2') > 0)
" 新块首行是代码：Code 组要命中 [AI] │ 形态
let s:c2 = index(s:L, '[AI] │ print(2)') + 1
call s:Check('visual_code_interrupt_head_colored', s:c2 > 0 && s:SynName(s:c2) ==# 'AgentShellCode')

" ---- C6. 打断之后只来一行、不带换行就轮末 ----
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "```\nfirst\n"}})
call agent_shell#render#Update({'sessionUpdate': 'usage_update', 'usage': {'inputTokens': 1, 'outputTokens': 2}})
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "second"}})
call agent_shell#render#EndTurn()
call s:Check('visual_code_fence_interrupt_then_more_code',
      \ index(s:Lines(), '│ first') > 0 && index(s:Lines(), '[AI] │ second') > 0)

" ---- C7. 首行是围栏但回答不以围栏开头（评审 W6 的反例：闭合行被误当开） ----
call s:ResetChat()
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "text\n```\ncode\n```\ntail\n"}})
call agent_shell#render#EndTurn()
let s:L = s:Lines()
call s:Check('visual_code_fence_mid_answer',
      \ index(s:L, '│ code') > 0 && index(s:L, 'tail') > 0 && index(s:L, '│ tail') == -1)

" ---- C8. 高亮关掉：不建 syntax、不设 conceallevel ----
call s:ResetChat()
let g:agent_shell_highlight = 0
call agent_shell#render#Open('right')
unlet g:agent_shell_highlight
call s:Check('visual_highlight_off_no_syntax', s:WinOut('silent syntax list AgentShellAI') !~# 'AgentShellAI')
call s:Check('visual_highlight_off_no_conceal', trim(s:WinOut('echo &l:conceallevel')) ==# '0')

" ================= D. 配色来源（builtin-colors）=================
" 取色值解析 execute('silent! highlight X') 的文本——不要用 synIDattr(…,'fg#')：
" CI 形态（-Nu NONE -es，tgc 关）下它读到空串。
" 两条隔离纪律：会留粘性位的用例用专用组（AgentShellCode）、放最后；
" 涉及 :colorscheme 的用例按同一 &background 比较（colorscheme default 会把 bg 设回 light）。
function! s:HlText(g) abort
  return execute('silent! highlight ' . a:g)
endfunction
function! s:Guifg(g) abort
  return get(matchlist(s:HlText(a:g), 'guifg=\(#\x\+\)'), 1, '')
endfunction
function! s:Ctermfg(g) abort
  return get(matchlist(s:HlText(a:g), 'ctermfg=\(\d\+\)'), 1, '')
endfunction
function! s:LinksTo(g) abort
  return get(matchlist(s:HlText(a:g), 'links to \(\w\+\)'), 1, '')
endfunction
function! s:IsCleared(g) abort
  return s:HlText(a:g) =~# 'cleared' && s:LinksTo(a:g) ==# ''
endfunction
function! s:Distinct(vals) abort
  let l:seen = {}
  for v in a:vals
    if v ==# '' || has_key(l:seen, v)
      return 0
    endif
    let l:seen[v] = 1
  endfor
  return 1
endfunction
" ---- 可辨识度（spec「内置配色的可辨识度」）——公式必须与 spec 逐字一致 ----
" 颜色距离 = 色相距离（环上最短弧，0–180°）+ 明度距离 × 150。
" #rrggbb → [h(0–360), s(0–1), l(0–1)]。饱和度为 0 的灰色色相记 0（精确判定，不设容差）。
function! s:Hsl(hex) abort
  let l:r = str2nr(a:hex[1 : 2], 16) / 255.0
  let l:g = str2nr(a:hex[3 : 4], 16) / 255.0
  let l:b = str2nr(a:hex[5 : 6], 16) / 255.0
  let l:mx = max([l:r, l:g, l:b])
  let l:mn = min([l:r, l:g, l:b])
  let l:l = (l:mx + l:mn) / 2
  let l:d = l:mx - l:mn
  if l:d == 0.0
    return [0.0, 0.0, l:l]
  endif
  let l:s = l:d / (1 - abs(2 * l:l - 1))
  if l:mx ==# l:r
    let l:h = 60 * fmod((l:g - l:b) / l:d, 6.0)
  elseif l:mx ==# l:g
    let l:h = 60 * ((l:b - l:r) / l:d + 2)
  else
    let l:h = 60 * ((l:r - l:g) / l:d + 4)
  endif
  " 负数归一必须在 ×60 之后——之前做会把 #eb6f92 算成 21585°
  if l:h < 0.0
    let l:h += 360.0
  endif
  return [l:h, l:s, l:l]
endfunction
" 256 色编号 → #rrggbb（xterm：16–231 是 6×6×6 立方，232–255 是灰阶）
function! s:CtermRgb(idx) abort
  if a:idx >= 232
    let l:v = 8 + (a:idx - 232) * 10
    return printf('#%02x%02x%02x', l:v, l:v, l:v)
  endif
  let l:i = a:idx - 16
  let l:lv = [0, 95, 135, 175, 215, 255]
  return printf('#%02x%02x%02x', l:lv[l:i / 36], l:lv[(l:i % 36) / 6], l:lv[l:i % 6])
endfunction
function! s:HueDist(a, b) abort
  let l:x = abs(s:Hsl(a:a)[0] - s:Hsl(a:b)[0])
  return l:x > 180.0 ? 360.0 - l:x : l:x
endfunction
function! s:ColorDist(a, b) abort
  return s:HueDist(a:a, a:b) + abs(s:Hsl(a:a)[2] - s:Hsl(a:b)[2]) * 150
endfunction
" 四主色在指定模式（'gui' 真彩 / 'cterm' 256 色）下的最差一对：[距离, 名字]
function! s:WorstPair(mode) abort
  let l:names = ['You', 'TOOL', 'PERM', 'AI']
  let l:rgb = {}
  for l:n in l:names
    let l:rgb[l:n] = a:mode ==# 'gui' ? s:Guifg('AgentShell' .. l:n) : s:CtermRgb(str2nr(s:Ctermfg('AgentShell' .. l:n)))
  endfor
  let l:worst = [1.0e9, '']
  for l:i in range(4)
    for l:j in range(l:i + 1, 3)
      if l:rgb[l:names[l:i]] ==# '' || l:rgb[l:names[l:j]] ==# ''
        return [-1.0, l:names[l:i] .. '-' .. l:names[l:j] .. '(empty)']
      endif
      let l:d = s:ColorDist(l:rgb[l:names[l:i]], l:rgb[l:names[l:j]])
      if l:d < l:worst[0]
        let l:worst = [l:d, l:names[l:i] .. '-' .. l:names[l:j]]
      endif
    endfor
  endfor
  return l:worst
endfunction
" 四主色六对的最差距离 ≥ 40（spec 阈值）；失败时把最差一对拼进断言名
function! s:ContrastOk(mode) abort
  let l:w = s:WorstPair(a:mode)
  return [l:w[0] >= 40.0, l:w[1] .. '=' .. printf('%.1f', l:w[0])]
endfunction
function! s:ColorsReset(mode) abort
  " 复位到指定档位 + dark，重新开窗
  if a:mode ==# ''
    unlet! g:agent_shell_colors
  else
    let g:agent_shell_colors = a:mode
  endif
  set background=dark
  call agent_shell#render#Open('right')
  let s:wid = win_getid(bufwinnr(s:b))
endfunction
function! s:HintCount() abort
  " 用 lambda 而不是字符串表达式：filter() 的字符串里引号套引号 + 中文，表现极隐蔽
  return len(filter(getbufline(s:b, 1, '$'), {_, v -> v =~# '^\[UI\]' && v =~# '无效'}))
endfunction

" ---- D1. 默认内置配色；四主色深 / 浅 × 真彩 / 256 色两两可辨识（spec：距离 ≥ 40）----
" 失败时断言名里带该维度最差的一对与距离（四个维度的最差对不同，所以四条）。
" 断言名带后缀：[ok] / dark_gui:You-TOOL=12.3 —— 一眼看出哪个维度、哪一对不够
call s:ColorsReset('')
call s:Check('colors_default_is_builtin', s:Guifg('AgentShellAI') !=# '' && s:LinksTo('AgentShellAI') ==# '')
let s:dark_ai = s:Guifg('AgentShellAI')
for s:mode in ['gui', 'cterm']
  let s:r = s:ContrastOk(s:mode)
  call s:Check('colors_palette_contrast_dark_' .. s:mode .. ':'
        \ .. (s:r[0] ? 'ok' : s:r[1]), s:r[0])
endfor
" 重要层的呈现互异：PERM 与 ERR 深色同色，但只有 PERM 粗——比较「色值 + 是否 bold」的复合键
call s:Check('colors_important_distinct',
      \ s:Distinct(map(['ERR', 'PERM', 'SESS'], 's:Guifg("AgentShell" .. v:val) .. (s:HlText("AgentShell" .. v:val) =~# "\\%(gui\\)\\?=bold" ? "+b" : "")')))
call s:Check('colors_perm_bold_dark',
      \ s:HlText('AgentShellPERM') =~# 'cterm=bold' && s:HlText('AgentShellPERM') =~# 'gui=bold'
      \ && s:HlText('AgentShellERR') !~# '\%(gui\)\?=bold')
set background=light
call agent_shell#render#Open('right')
for s:mode in ['gui', 'cterm']
  let s:r = s:ContrastOk(s:mode)
  call s:Check('colors_palette_contrast_light_' .. s:mode .. ':'
        \ .. (s:r[0] ? 'ok' : s:r[1]), s:r[0])
endfor
call s:Check('colors_perm_bold_light',
      \ s:HlText('AgentShellPERM') =~# 'cterm=bold' && s:HlText('AgentShellPERM') =~# 'gui=bold'
      \ && s:HlText('AgentShellERR') !~# '\%(gui\)\?=bold')
call s:Check('colors_light_scheme_values',
      \ s:Ctermfg('AgentShellYou') ==# '30' && s:Ctermfg('AgentShellTOOL') ==# '65')
let s:light_ai = s:Guifg('AgentShellAI')
call s:Check('colors_light_differs_from_dark', s:dark_ai !=# '' && s:light_ai !=# '' && s:dark_ai !=# s:light_ai)

" ---- D2. 跟随主题 ----
call s:ColorsReset('theme')
call s:Check('colors_theme_mode', s:LinksTo('AgentShellAI') ==# 'String')

" ---- D3. 完全不着色 ----
call s:ColorsReset('none')
call s:Check('colors_none_mode', hlexists('AgentShellAI') && s:IsCleared('AgentShellAI'))
call s:Check('colors_none_keeps_conceal',
      \ trim(s:WinOut('echo &l:conceallevel')) ==# '2' && s:WinOut('silent syntax list AgentShellFold') =~# 'conceal')

" ---- D4. 切换档位后新档位生效 ----
call s:ColorsReset('')
call s:ColorsReset('theme')
call s:Check('colors_switch_builtin_to_theme', s:LinksTo('AgentShellAI') ==# 'String')
call s:ColorsReset('none')
call s:Check('colors_switch_theme_to_none', s:IsCleared('AgentShellAI'))
call s:ColorsReset('')
call s:Check('colors_switch_none_to_builtin', s:Guifg('AgentShellAI') !=# '')

" ---- D5. 切换 colorscheme ----
" builtin：colorscheme default 会把 bg 设回 light → 与 light 下重新 Open 的值比较
call s:ColorsReset('')
let s:before_dark = s:Guifg('AgentShellAI')
colorscheme default
let s:after_cs = s:Guifg('AgentShellAI')
set background=light
call agent_shell#render#Open('right')
let s:light_reopen = s:Guifg('AgentShellAI')
call s:Check('colors_survive_colorscheme',
      \ s:after_cs !=# '' && s:after_cs ==# s:light_reopen && s:after_cs !=# s:before_dark)
" none：切完仍无色（读的是 fresh 组——CI 里没有粘性位）
call s:ColorsReset('none')
colorscheme default
call s:Check('colors_none_survives_colorscheme', s:IsCleared('AgentShellAI'))
" theme：不重做就是 cleared（B1）。先确认读的组无粘性
call s:ColorsReset('theme')
call s:Check('colors_theme_follows_colorscheme_pre', s:LinksTo('AgentShellAI') ==# 'String')
colorscheme evening
call s:Check('colors_theme_follows_colorscheme', s:LinksTo('AgentShellAI') ==# 'String')
" 另一个标签页里切 colorscheme
call s:ColorsReset('')
set background=dark
call agent_shell#render#Open('right')
let s:tab_before = s:Guifg('AgentShellAI')
tabnew
colorscheme blue
tabnext 1
let s:tab_after = s:Guifg('AgentShellAI')
tabonly!
call s:Check('colors_survive_in_other_tab', s:tab_before !=# '' && s:tab_before ==# s:tab_after)
" 窗口未开时切 colorscheme，之后开窗按当前档位呈现
call agent_shell#render#Open('right')
if s:wid != 0 && winbufnr(s:wid) != -1
  call win_execute(s:wid, 'close')
endif
set background=dark
colorscheme evening
call agent_shell#render#Open('right')
let s:wid = win_getid(bufwinnr(s:b))
call s:Check('colors_no_window_defers', s:Guifg('AgentShellAI') !=# '')

" ---- D6. 非法取值 ----
call s:ColorsReset('')
let s:builtin_ai = s:Guifg('AgentShellAI')
call s:ResetChat()
call s:ColorsReset('rainbow')
call s:Check('colors_invalid_string', s:Guifg('AgentShellAI') ==# s:builtin_ai && s:HintCount() > 0)
let s:hint_n = s:HintCount()
call agent_shell#render#Open('right')
call s:Check('colors_invalid_hinted_once', s:HintCount() == s:hint_n)
" 必须包 try/catch：不判类型时 Open 会抛 E1030，异常会让 Check 的条件读到上一档的残留值
" 而恰好通过——突变 ⑦ 实测就是这样漏掉的
let s:num_err = ''
try
  call s:ColorsReset(0)
catch
  let s:num_err = v:exception
endtry
call s:Check('colors_invalid_number', s:num_err ==# '' && s:Guifg('AgentShellAI') ==# s:builtin_ai && s:HintCount() > 0)
" highlight=0 优先于 colors
call s:ResetChat()
let g:agent_shell_colors = 'builtin'
let g:agent_shell_highlight = 0
call agent_shell#render#Open('right')
call s:Check('colors_highlight_off_wins', s:WinOut('silent syntax list AgentShellAI') !~# 'AgentShellAI')
unlet! g:agent_shell_highlight g:agent_shell_colors
set background=dark
call agent_shell#render#Open('right')
let s:wid = win_getid(bufwinnr(s:b))

" ---- D7. 升级路径（放最后：预埋的粘性位永久存在）----
" 用 AgentShellCode——它带底色，同时覆盖「粘性」与「带底色」两种残留
highlight default link AgentShellCode Comment
call s:ColorsReset('')
call s:ColorsReset('none')
call s:Check('colors_switch_to_none_after_upgrade',
      \ s:IsCleared('AgentShellCode') && s:HlText('AgentShellCode') !~# 'ctermbg=\|guibg=')

if s:wid != 0 && winbufnr(s:wid) != -1
  call win_execute(s:wid, 'close')
endif
call writefile([printf('SUMMARY visual: %d passed, %d failed', s:passed, s:failed)], '/tmp/as_visual_result.txt', 'a')
if s:failed > 0
  cquit 1
endif
qall!
