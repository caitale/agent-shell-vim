" test_steer_err_ctx.vim — 首探错误时附件保留（add-context-and-cancel 复审 FAIL 项回归）
" 前置：MOCK_STEER=err（steering 首探返回 -32000，非 -32601——不降级、计入探测）
" 断言：错误分支清 steer_last_blocks 快照但**不动附件槽**（spec「未成功提交不清空」）
" 用法：MOCK_STEER=err vim -Nu NONE -n -es -S t/test_steer_err_ctx.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_steer_err_ctx_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_steer_err_ctx_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_steer_err_ctx_result.txt')

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_steer_err_ctx_reg.json'
call agent_shell#sessions#ResetForTest()

AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功'
    break
  endif
endwhile

call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///tmp/steererr.txt', 'mime': 'text/plain', 'text': 'STEERERR', 'label': 'steererr.txt'})
call agent_shell#session#SteerText('steer-err-probe')
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# 'steering 失败'
    break
  endif
endwhile
" 错误呈现 + 附件保留 + 提示
call s:Check('steer_err_shown', s:Chat() =~# 'steering 失败（-32000）')
call s:Check('steer_err_keeps_ctx', len(agent_shell#session#PendingContext()) == 1)
call s:Check('steer_err_keeps_hint', s:Chat() =~# '附件已保留在待发区')
" 待发区仍在渲染
call s:Check('steer_err_ctx_block', s:Chat() =~# '\[CTX\]   1\. steererr\.txt')
" 消息没发出 → 不回显（fix-user-echo design D6 读写点 ④）：首探其他错误时
" steer_last_text 被清空，聊天里不该出现这条的 [你·STEER]
call s:Check('steer_err_no_echo',
      \ len(filter(copy(getbufline(bufnr('agent-shell-chat'), 1, '$')), 'v:val =~# "^\[你·STEER\] steer-err-probe"')) == 0)
" 保留的附件之后能正常随普通 prompt 发出
call agent_shell#session#ClearContext()

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
