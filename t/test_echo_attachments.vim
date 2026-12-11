" test_echo_attachments.vim — 回显与附件的交互（fix-user-echo tasks 7.3 / 7.4）
" 断言：
"   ① 带附件的转向只回显用户文字——不出现 <attached: 字样、不泄漏附件正文
"      （旧 EchoSteerText 从 blocks 取首个 text block，text 模式下会把拼进去的
"        附件正文当成用户消息显示；现在取用户原文）
"   ② 回显必须在 CommitAttachments 之前：带附件发送后 [你] 行在 [CTX] 携带日志
"      之前（Commit 触发 ContextChanged 原地删插 [CTX] 块并调 input_lnum，
"      实测「回显 → Commit」锚点正确；调换需重新验证）
" 计数纪律：所有「恰 N 条」用 len(filter()) == N。
" 用法：vim -Nu NONE -n -es -S t/test_echo_attachments.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_echo_att_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_echo_att_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_echo_att_result.txt')

function! s:Lines() abort
  return getbufline(bufnr('agent-shell-chat'), 1, '$')
endfunction
function! s:Chat() abort
  return join(s:Lines(), "\n")
endfunction
" 全 buffer 里含 needle 的行数（不限定前缀——用来断言「任何地方都不出现」）
function! s:Hits(needle) abort
  return len(filter(copy(s:Lines()), 'stridx(v:val, a:needle) >= 0'))
endfunction
function! s:Idx(exact) abort
  return index(s:Lines(), a:exact)
endfunction

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
" 强制 text 模式：附件正文会拼成 <attached:…> 文本块——这正是旧实现会泄漏的形态
let g:agent_shell_agents = {'mock': {'cmd': ['python3', 't/mock_agent.py'], 'context_mode': 'text'}}
let g:agent_shell_registry_path = '/tmp/as_echo_att_reg.json'
call agent_shell#sessions#ResetForTest()

AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功'
    break
  endif
endwhile
call s:Check('att_mode_is_text', agent_shell#session#ContextModeName() ==# 'text')

" ---- ① 带附件的转向：只回显用户文字 ----
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///a.txt', 'mime': 'text/plain', 'text': 'ATTACH-BODY-SECRET', 'label': 'a.txt'})
call agent_shell#session#SteerText('steer-with-attachment')
let s:d = localtime() + 5
while localtime() < s:d
  sleep 100m
  if s:Chat() =~# '上下文已携带'
    break
  endif
endwhile
call s:Check('steer_att_echoes_user_text',
      \ len(filter(copy(s:Lines()), 'v:val ==# "[你·STEER] steer-with-attachment"')) == 1)
call s:Check('steer_att_no_attached_tag', s:Hits('<attached:') == 0)
call s:Check('steer_att_no_body_leak', s:Hits('ATTACH-BODY-SECRET') == 0)
" 附件确实随请求带走了
call s:Check('steer_att_committed', len(agent_shell#session#PendingContext()) == 0 && s:Chat() =~# '上下文已携带 1 项：a.txt')

" ---- ② 回显在 Commit 之前：[你] 行先于 [CTX] 携带日志 ----
" 重新起一个干净的会话段：用唯一文本，避免与上面的行混淆
call agent_shell#session#AddContext({'kind': 'file', 'uri': 'file:///b.txt', 'mime': 'text/plain', 'text': 'B-BODY', 'label': 'b.txt'})
call agent_shell#session#SendPromptText('echo-before-commit')
sleep 600m
let s:i_you = s:Idx('[你] echo-before-commit')
" [CTX] 携带日志行的完整文本含标签名
let s:ctx_line = '[CTX] 上下文已携带 1 项：b.txt'
let s:i_ctx = s:Idx(s:ctx_line)
call s:Check('echo_before_commit_order', s:i_you >= 0 && s:i_ctx >= 0 && s:i_you < s:i_ctx)
" 回显恰一条
call s:Check('echo_before_commit_exactly_once',
      \ len(filter(copy(s:Lines()), 'v:val ==# "[你] echo-before-commit"')) == 1)
" 待发区已清（Commit 执行过）
call s:Check('echo_before_commit_ctx_cleared', s:Chat() !~# '\[CTX\] 待发上下文')
call s:Check('echo_before_commit_no_body_leak', s:Hits('<attached:') == 0 && s:Hits('B-BODY') == 0)
" 发送后位置位（有用户文字 → 置位）
call s:Check('echo_before_commit_flag_set', agent_shell#session#IsBusy() && agent_shell#session#IsTurnEchoed())

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
