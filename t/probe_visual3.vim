" 三审探针（手动，不进 run.sh）：syntax region 断行 / 定义顺序 / clear / conceal
" 跑法（仓库根）：vim -Nu NONE -n -es -S t/probe_visual3.vim -c 'qa!'
" 输出：/tmp/asv3/p1.out（先 mkdir -p /tmp/asv3）
set nomore
let s:out = '/tmp/asv3/p1.out'
let s:rows = []
function! P(s)
  " 只累积，结束时一次写盘（整文件重写会滚雪球）
  call add(s:rows, a:s)
endfunction
function! Flush()
  call writefile(s:rows, s:out)
endfunction
set rtp^=/Users/tale/workspace/vim/agent-shell-vim
let g:agent_shell_right_width = 60
runtime! plugin/agent-shell.vim
call agent_shell#render#Log('ACP', 'warm')
call agent_shell#render#Open('right')
let s:b = bufnr('agent-shell-chat')
let s:wid = win_getid(bufwinnr(s:b))
let s:sep = index(getbufline(s:b, 1, '$'), '── input ──')
call appendbufline(s:b, s:sep - 1, ['[AI] head', 'cont1', 'cont2', '[ACP] x', 'bare-after-acp', '▸ TOOL t: done «as»1', '  out', '«/as»', '[AI] …（思考中）', 'plain cont', '[你] hi', '[AI] ```python', '│ print(1)', '```', 'after'])
let s:lines = getbufline(s:b, 1, '$')
let s:base = index(s:lines, '[AI] head') + 1

" synID 必须在窗口上下文里求值；win_execute 只能执行命令 → 经 buf 变量回读
function! Syn(l, c)
  call win_execute(s:wid, 'call setbufvar(bufnr(), "as_syn", synID(' . a:l . ',' . a:c . ',1))')
  return getbufvar(s:b, 'as_syn')
endfunction
function! Name(id)
  return a:id == 0 ? 'NONE' : synIDattr(a:id, 'name')
endfunction
" 窗口上下文里执行命令并取回它的输出（execute()）
function! WinOut(cmd)
  call win_execute(s:wid, 'call setbufvar(bufnr(), "as_out", execute("' . substitute(a:cmd, '"', '\\"', 'g') . '"))')
  return getbufvar(s:b, 'as_out')
endfunction

function! Dump(tag)
  call P('=== ' . a:tag . ' ===')
  let lines = getbufline(s:b, 1, '$')
  for i in range(0, 14)
    let l = s:base + i
    call P(printf('L%02d [%s] %s', l, lines[l - 1], Name(Syn(l, 1))))
  endfor
  call P('  cont1 col3=' . Name(Syn(s:base + 1, 3)) . '  cont1 col5=' . Name(Syn(s:base + 1, 5)))
  call P('  conceallevel/concealcursor=' . WinOut('echo &l:conceallevel . "/" . &l:concealcursor'))
  call P('  syntax list AgentShellAI: ' . substitute(WinOut('silent syntax list AgentShellAI'), "\n", ' | ', 'g'))
endfunction

call Dump('CURRENT SetupHighlight')

" ---- 方案 A：design D1/D2/D4/D7 原样（思考行 match 定义在 region 之后）----
call win_execute(s:wid, 'syntax clear AgentShell*')
call win_execute(s:wid, 'syntax match AgentShellYou "^\[你].*"')
call win_execute(s:wid, 'syntax match AgentShellACP "^\[ACP].*"')
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=/^\ze\[\(你\|ACP\)\|^\ze▸ TOOL\|^\ze── input/')
call win_execute(s:wid, 'syntax match AgentShellFold "«as»\|«/as»" conceal')
call win_execute(s:wid, 'syntax match AgentShellThink "^\[AI\] …（思考中）.*"')
call win_execute(s:wid, 'syntax match AgentShellCode "^│ .*"')
call Dump('DESIGN (think after region)')

" ---- 方案 B：思考行 match 定义在 region 之前（评审 W2 的反例）----
call win_execute(s:wid, 'syntax clear AgentShell*')
call win_execute(s:wid, 'syntax match AgentShellThink "^\[AI\] …（思考中）.*"')
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=/^\ze\[\(你\|ACP\)\|^\ze▸ TOOL\|^\ze── input/')
call Dump('ORDER think-first (W2 counter-example)')

" ---- 方案 C：代码行放进 contains= ----
call win_execute(s:wid, 'syntax clear AgentShell*')
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=/^\ze\[\(你\|ACP\)\|^\ze▸ TOOL\|^\ze── input/ contains=AgentShellCode')
call win_execute(s:wid, 'syntax match AgentShellCode "^│ .*"')
call win_execute(s:wid, 'syntax match AgentShellFold "«as»\|«/as»" conceal')
call Dump('CONTAINS code')

" ---- 重定义同名 region 不 clear：旧定义是否残留 ----
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=/^\ze\[你\]/')
call Dump('REDEF no clear')

" ---- clear 之后 ----
call win_execute(s:wid, 'syntax clear AgentShell*')
call P('after clear: L' . s:base . '=' . Name(Syn(s:base, 1)) . ' L' . (s:base + 2) . '=' . Name(Syn(s:base + 2, 1)))
" ---- conceal 断言的可行写法 ----
call win_execute(s:wid, 'syntax match AgentShellFold "«as»\|«/as»" conceal')
call P('syntax list AgentShellFold: ' . substitute(WinOut('silent syntax list AgentShellFold'), "\n", ' | ', 'g'))
call P('synIDattr(id, "conceal") => [' . synIDattr(Syn(s:base + 5, 18), 'conceal') . ']')
let s:tl = getbufline(s:b, s:base + 5)[0]
for c in range(strlen(s:tl))
  call P('  L' . (s:base + 5) . 'c' . (c + 1) . ' [' . strpart(s:tl, c, 1) . '] ' . Name(Syn(s:base + 5, c + 1)))
endfor
call Flush()
qall!
