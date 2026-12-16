" 三审探针 2（手动，不进 run.sh）：D2 两条契约的可测性
"   ① 思考行 match 必须定义在 AI region 之后（评审 W2）
"   ② 重复调用 SetupHighlight 前必须 syntax clear（评审 W5）
" 跑法（仓库根）：mkdir -p /tmp/asv3 && vim -Nu NONE -n -es -S t/probe_visual3b.vim -c 'qa!'
" 输出：/tmp/asv3/p2.out
set nomore
let s:out = '/tmp/asv3/p2.out'
let s:rows = []
function! P(s)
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
call agent_shell#render#Open('right')   # 第二次 Open：真实场景里 :AgentOpen 被重复调用
let s:b = bufnr('agent-shell-chat')
let s:wid = win_getid(bufwinnr(s:b))
let s:sep = index(getbufline(s:b, 1, '$'), '── input ──')
call appendbufline(s:b, s:sep - 1, ['[AI] …（思考中）', 'plain cont', '[你] hi'])
let s:lines = getbufline(s:b, 1, '$')
let s:base = index(s:lines, '[AI] …（思考中）') + 1
function! Syn(l, c)
  call win_execute(s:wid, 'call setbufvar(bufnr(), "as_syn", synID(' . a:l . ',' . a:c . ',1))')
  return getbufvar(s:b, 'as_syn')
endfunction
function! Name(id)
  return a:id == 0 ? 'NONE' : synIDattr(a:id, 'name')
endfunction
function! WinOut(cmd)
  call win_execute(s:wid, 'call setbufvar(bufnr(), "as_out", execute("' . substitute(a:cmd, '"', '\\"', 'g') . '"))')
  return getbufvar(s:b, 'as_out')
endfunction

" ---- 现状：两次 :AgentOpen 后，各高亮组在 syntax list 里各出现几次 ----
let sl = WinOut('silent syntax list AgentShellAI')
call P('CURRENT after 2x Open: AgentShellAI defs = ' . len(filter(split(sl, "\n"), 'v:val =~# ''^AgentShellAI''')))
for i in range(0, 2)
  call P(printf('  L%02d [%s] %s', s:base + i, s:lines[s:base + i - 1], Name(Syn(s:base + i, 1))))
endfor

" ---- 契约 ①：思考行 match 先于 region 定义 → 下一条回答的续行被吞 ----
call win_execute(s:wid, 'syntax clear AgentShell*')
call win_execute(s:wid, 'syntax match AgentShellThink "^\[AI\] …（思考中）.*"')
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=/^\ze\[你\]/')
call P('CONTRACT-1 think-first: L' . s:base . '=' . Name(Syn(s:base, 1)) . ' L' . (s:base+1) . '=' . Name(Syn(s:base + 1, 1)))
call win_execute(s:wid, 'syntax clear AgentShell*')
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=/^\ze\[你\]/')
call win_execute(s:wid, 'syntax match AgentShellThink "^\[AI\] …（思考中）.*"')
call P('CONTRACT-1 region-first: L' . s:base . '=' . Name(Syn(s:base, 1)) . ' L' . (s:base+1) . '=' . Name(Syn(s:base + 1, 1)))

" ---- 契约 ②：不 clear 重定义 → 旧 end 残留 ----
" 现在 region-first 的 end 是 [你]；再定义一个 end 含 [ACP] 的——旧的那个还在吗？
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=/^\ze\[\(你\|ACP\)\]/')
let sl2 = WinOut('silent syntax list AgentShellAI')
call P('CONTRACT-2 redef-no-clear: defs = ' . len(filter(split(sl2, "\n"), 'v:val =~# ''^AgentShellAI''')) . ' ; think still wins? L' . s:base . '=' . Name(Syn(s:base, 1)))
" 用 clear 再定义一次：只剩 1 个
call win_execute(s:wid, 'syntax clear AgentShell*')
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=/^\ze\[你\]/')
let sl3 = WinOut('silent syntax list AgentShellAI')
call P('CONTRACT-2 after clear: defs = ' . len(filter(split(sl3, "\n"), 'v:val =~# ''^AgentShellAI''')))
" syntax clear AgentShell* 会不会连带清掉同窗口的其他语法（用户在聊天 buffer 里不会有别的 syntax，这里只确认不报错）
call win_execute(s:wid, 'syntax clear AgentShell*')
call P('clear on empty: ok, L' . s:base . '=' . Name(Syn(s:base, 1)))
call Flush()
qall!
