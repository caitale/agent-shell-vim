" test_pick_cmd.vim — :AgentPick 命令注册与文档面（2026-12-06）
" 交互 inputlist 在 headless -es 下会中断脚本（实测：调用后无后续行执行）
" ——交互本体不可 headless 测；本场景钉住非交互可测面：
"   命令注册存在 / Pick() 函数可寻址 / preset 名单组装（含用户自定义表）
" 用法：vim -Nu NONE -n -es -S t/test_pick_cmd.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_pick_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_pick_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_pick_result.txt')

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'

" 1. 命令已注册（无参命令）
call s:Check('pick_command_registered', exists(':AgentPick') == 2)

" 2. Pick 函数经 # 全局名可寻址（命令体调用链的符号）
call s:Check('pick_func_addressable',
      \ type(function('agent_shell#session#Pick')) == v:t_func)

" 3. preset 名单组装（Pick 的数据源；含用户自定义覆盖语义）
let s:names = agent_shell#presets#Names()
call s:Check('pick_names_builtin',
      \ index(s:names, 'mock') >= 0 && index(s:names, 'claude') >= 0 && index(s:names, 'pi') >= 0)

" 4. 用户自定义表合并进名单（同名覆盖场景）
let g:agent_shell_agents = {'myagent': {'cmd': ['echo'], 'desc': 'x'}}
let s:names2 = agent_shell#presets#Names()
call s:Check('pick_names_user_merge', index(s:names2, 'myagent') >= 0)
unlet g:agent_shell_agents

echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
