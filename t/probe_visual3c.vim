" 三审探针 3（手动，不进 run.sh）：扫地僧 Major 2 / Major 3 的两个替代方案
"   ① AI region 的 start 直接排除思考行（\@!）——定义顺序不再是契约
"   ② 围栏代码块纯 syntax region（不改 buffer 文本、无 in_code 状态机）
" 跑法（仓库根）：mkdir -p /tmp/asv3 && vim -Nu NONE -n -es -S t/probe_visual3c.vim -c 'qa!'
" 输出：/tmp/asv3/p3.out
set nomore
let s:out = '/tmp/asv3/p3.out'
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
let s:b = bufnr('agent-shell-chat')
let s:wid = win_getid(bufwinnr(s:b))
let s:sep = index(getbufline(s:b, 1, '$'), '── input ──')
call appendbufline(s:b, s:sep - 1, [
      \ '[AI] …（思考中）', 'plain cont',
      \ '[AI] ```python', 'print(1)', '```', 'after',
      \ '[ACP] x',
      \ '[AI] text', '```js', 'let a',
      \ '[PERM] p',
      \ '[AI] unclosed', 'foo', '```', 'bar'])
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
let s:END = '/^\ze\[\(你\|ACP\|PERM\)\|^\ze▸ TOOL\|^\ze«\/as»\|^\ze── input/'
function! Dump(tag, from, to)
  call P('=== ' . a:tag . ' ===')
  let lines = getbufline(s:b, 1, '$')
  for l in range(a:from, a:to)
    call P(printf('L%02d [%s] %s', l, lines[l - 1], Name(Syn(l, 1))))
  endfor
endfunction
let s:f = index(getbufline(s:b, 1, '$'), '[AI] …（思考中）') + 1
let s:t = s:f + 15

" ---- ① start 排除思考行；思考行 match 故意定义在 region 之前（最坏顺序）----
call win_execute(s:wid, 'syntax clear AgentShell*')
call win_execute(s:wid, 'syntax match AgentShellYou "^\[你].*"')
call win_execute(s:wid, 'syntax match AgentShellACP "^\[ACP].*"')
call win_execute(s:wid, 'syntax match AgentShellPERM "^\[PERM].*"')
call win_execute(s:wid, 'syntax match AgentShellThink "^\[AI\] …（思考中）.*"')
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]\%( …（思考中）\)\@!/ end=' . s:END . ' contains=AgentShellCode')
" ---- ② 围栏 region：contained 在 AI 里；首行围栏在 [AI] 之后第 6 列起 ----
call win_execute(s:wid, 'syntax region AgentShellCode contained matchgroup=AgentShellFence start=/\%(\%6c\|^\)```.*$/ end=/^```.*$/')
call Dump('EXCLUDED start + fence region (think match defined FIRST)', s:f, s:t)
call P('  L' . (s:f + 2) . ' col1 (label)=' . Name(Syn(s:f + 2, 1)) . ' col6 (fence)=' . Name(Syn(s:f + 2, 6)) . ' col9 (python)=' . Name(Syn(s:f + 2, 9)))
call P('  L' . (s:f + 3) . ' col5 (print)=' . Name(Syn(s:f + 3, 5)))

" ---- 对照：start 不排除（旧契约），同样把 think match 定义在前 ----
call win_execute(s:wid, 'syntax clear AgentShell*')
call win_execute(s:wid, 'syntax match AgentShellYou "^\[你].*"')
call win_execute(s:wid, 'syntax match AgentShellACP "^\[ACP].*"')
call win_execute(s:wid, 'syntax match AgentShellPERM "^\[PERM].*"')
call win_execute(s:wid, 'syntax match AgentShellThink "^\[AI\] …（思考中）.*"')
call win_execute(s:wid, 'syntax region AgentShellAI start=/^\[AI\]/ end=' . s:END . ' contains=AgentShellCode')
call win_execute(s:wid, 'syntax region AgentShellCode contained matchgroup=AgentShellFence start=/\%(\%6c\|^\)```.*$/ end=/^```.*$/')
call Dump('CONTROL plain start (think match FIRST)', s:f, s:f + 2)
call Flush()
qall!
