" _registry_child.vim — test_registry_concurrent.vim 的子进程脚本
" 由父进程用 job_start 在**另一个工作目录**里启动，共用同一个登记表文件。
" 登记完写信号文件就退出（不死等父进程——避免挂起）。
"
" 参数经环境变量传入（-S 脚本没有 argv）：
"   AS_RC_REG    共用的登记表文件
"   AS_RC_SID    本进程要登记的 sessionId
"   AS_RC_CWD    登记用的 cwd（父进程已 resolve）
"   AS_RC_DONE   信号文件
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = $AS_RC_REG
call agent_shell#sessions#ResetForTest()
let s:ok = 0
try
  call agent_shell#sessions#Register('mock', $AS_RC_SID, 'child', $AS_RC_CWD)
  let s:ok = 1
catch
  let s:ok = 0
endtry
call writefile([s:ok], $AS_RC_DONE)
qa!
