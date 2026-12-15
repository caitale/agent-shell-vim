" test_perm_option.vim — 权限答复回发的是请求里真实存在的 optionId（fix-perm-option-id）
" 用法：vim -Nu NONE -n -es -S t/test_perm_option.vim -c 'qa!'
"
" 背景：v0.1.0–v0.6.0 的 y / n 写死回发 allow_once / reject_once，而真实桥的 optionId 是
" allow-once（claude-agent-acp）/ yes、no（pi-acp）。mock 夹具此前恰好发 allow_once，把它掩护了。
" 现在 mock 发 claude 的真实形状（optionId ≠ kind、只发 name）；别的形态用 Dispatch 注入。
"
" 断言回发的 optionId：g:agent_shell_debug 落盘 → readfile → 找 id 对应的响应。
" Dispatch 注入的权限请求 id 用 5000+（mock 不认识，会忽略答复——正好只验「我们发了什么」）。
let s:passed = 0
let s:failed = 0
let s:out = '/tmp/as_permopt_result.txt'
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], s:out, 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], s:out, 'a')
  endif
endfunction
call writefile([], s:out)

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_registry_path = '/tmp/as_permopt_reg.json'
call delete('/tmp/as_permopt_reg.json', 'rf')
call agent_shell#sessions#ResetForTest()
let g:agent_shell_debug = '/tmp/as_permopt_debug.jsonl'
call delete(g:agent_shell_debug, 'rf')

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction
" 流量里 id == rid 的响应（客户端发出的那条）
function! s:ResponseFor(rid) abort
  if !filereadable(g:agent_shell_debug)
    return {}
  endif
  for line in readfile(g:agent_shell_debug)
    try
      let m = json_decode(line)
    catch
      continue
    endtry
    if has_key(m, 'id') && m['id'] ==# a:rid && has_key(m, 'result')
      return m
    endif
  endfor
  return {}
endfunction
" 进轮次并等到权限挂起
function! s:EnterWithPerm() abort
  call agent_shell#session#SendPromptText('t-perm')
  let l:d = localtime() + 6
  while localtime() < l:d
    sleep 100m
    if agent_shell#session#PendingPerm() > 0
      return 1
    endif
  endwhile
  return 0
endfunction
" 注入 id = 0 的权限请求
function! s:Inject0(options) abort
  call agent_shell#session#Dispatch({'jsonrpc': '2.0', 'id': 0, 'method': 'session/request_permission',
        \ 'params': {'sessionId': agent_shell#session#SessionId(), 'options': a:options}})
endfunction
" 注入一个指定 options 的权限请求（id = 5000 + n）
function! s:Inject(n, options) abort
  call agent_shell#session#Dispatch({'jsonrpc': '2.0', 'id': 5000 + a:n, 'method': 'session/request_permission',
        \ 'params': {'sessionId': agent_shell#session#SessionId(), 'options': a:options}})
endfunction

AgentOpen
AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running() | break | endif
endwhile
sleep 300m

" ---- A. mock 的真实形状（claude-agent-acp）：allow-once / reject ----
call s:Check('permopt_in_turn', s:EnterWithPerm())
" 选项名来自 name（新 mock 不发 text）
call s:Check('permopt_label_from_name', s:Chat() =~# '\[Yes | No\]')
" 聊天窗里按 y（走 SetupWindow 的 buffer 映射）。答复后 PendingPerm 归零，先记下 id
let s:rid1 = agent_shell#session#PendingPerm()
let s:w = bufwinnr('agent-shell-chat')
call win_execute(win_getid(s:w), 'normal y')
sleep 500m
let s:r = s:ResponseFor(s:rid1)
call s:Check('permopt_allow_once_is_real_id',
      \ !empty(s:r) && s:r['result']['outcome']['optionId'] ==# 'allow-once')
" 让这一轮跑完
let s:d = localtime() + 6
while localtime() < s:d
  sleep 100m
  if agent_shell#session#PendingPerm() > 0
    AgentPermAllow
  endif
  if !agent_shell#session#IsBusy() | break | endif
endwhile
sleep 500m

" ---- B. 拒绝：回发 reject ----
call s:Check('permopt_in_turn_2', s:EnterWithPerm())
let s:rid2 = agent_shell#session#PendingPerm()
AgentPermReject
sleep 500m
let s:r = s:ResponseFor(s:rid2)
call s:Check('permopt_reject_is_real_id', !empty(s:r) && s:r['result']['outcome']['optionId'] ==# 'reject')
sleep 800m

" ---- C. 注入 pi-acp 的形状：yes / no ----
call s:Check('permopt_in_turn_3', s:EnterWithPerm())
" 先把真实挂起的那个答掉，再注入（同一时刻只跟踪一个）
AgentPermReject
sleep 800m
call s:Inject(1, [{'optionId': 'yes', 'name': 'Yes', 'kind': 'allow_once'},
                  \ {'optionId': 'no', 'name': 'No', 'kind': 'reject_once'}])
call s:Check('permopt_pi_injected', agent_shell#session#PendingPerm() ==# 5001)
AgentPermAllow
sleep 400m
let s:r = s:ResponseFor(5001)
call s:Check('permopt_pi_allow_sends_yes', !empty(s:r) && s:r['result']['outcome']['optionId'] ==# 'yes')

" ---- D. claude 的 3 选项形态：y 取第一个 allow 类（一次性允许）----
call s:Inject(2, [{'optionId': 'allow-once', 'name': 'Yes', 'kind': 'allow_once'},
                  \ {'optionId': 'allow-with-updates', 'name': 'Yes, and skip asking', 'kind': 'allow_always'},
                  \ {'optionId': 'reject', 'name': 'No', 'kind': 'reject_once'}])
AgentPermAllow
sleep 400m
let s:r = s:ResponseFor(5002)
call s:Check('permopt_three_options_first_allow', !empty(s:r) && s:r['result']['outcome']['optionId'] ==# 'allow-once')

" ---- E. 全是 allow 类（pi 的 choice-N 形态）：n 提示且不发 ----
call s:Inject(3, [{'optionId': 'choice-0', 'name': 'A', 'kind': 'allow_once'},
                  \ {'optionId': 'choice-1', 'name': 'B', 'kind': 'allow_always'}])
let s:b = index(getbufline(bufnr('agent-shell-chat'), 1, '$'), '── input ──')
AgentPermReject
sleep 400m
call s:Check('permopt_no_reject_kind_not_sent', empty(s:ResponseFor(5003)))
let L = getbufline(bufnr('agent-shell-chat'), 1, '$')
let s:sep = index(L, '── input ──')
call s:Check('permopt_no_reject_kind_hinted',
      \ len(filter(copy(L[s:b : s:sep - 1]), 'stridx(v:val, "没有拒绝类选项") >= 0')) == 1)
call s:Check('permopt_no_reject_keeps_pending', agent_shell#session#PendingPerm() ==# 5003)
" 清掉这个注入的挂起
call agent_shell#session#PermAnswer('choice-0')
sleep 300m

" ---- F. 选项名的回退链 ----
call s:Inject(4, [{'optionId': 'x1', 'text': '允许一次', 'name': 'Yes', 'kind': 'allow_once'}])
call s:Check('permopt_label_prefers_text', s:Chat() =~# '\[允许一次\]')
AgentPermAllow
sleep 300m
" text 存在但为空串 → 应回退到 name（get 的默认值在这种情况下不回退）
call s:Inject(5, [{'optionId': 'x2', 'text': '', 'name': 'Yes', 'kind': 'allow_once'}])
call s:Check('permopt_label_empty_text_falls_back', s:Chat() =~# '\[Yes\]' && s:Chat() !~# '\[x2\]')
AgentPermAllow
sleep 300m
" 都没有 → optionId
call s:Inject(6, [{'optionId': 'x3', 'kind': 'allow_once'}])
call s:Check('permopt_label_falls_to_id', s:Chat() =~# '\[x3\]')
AgentPermAllow
sleep 300m

" ---- F2. 请求 id 为 0（claude-agent-acp 的首个权限请求就是 id=0）----
call s:Inject0([{'optionId': 'allow-once', 'name': 'Yes', 'kind': 'allow_once'},
      \ {'optionId': 'reject', 'name': 'No', 'kind': 'reject_once'}])
call s:Check('permopt_id_zero_is_pending', agent_shell#session#PendingPerm() ==# 0)
" 聊天窗按 y：守卫不再把 id=0 当「无挂起」
let s:w = bufwinnr('agent-shell-chat')
call win_execute(win_getid(s:w), 'normal y')
sleep 400m
let s:r = s:ResponseFor(0)
call s:Check('permopt_id_zero_y_key',
      \ !empty(s:r) && s:r['result']['outcome']['optionId'] ==# 'allow-once')
call s:Check('permopt_id_zero_cleared', agent_shell#session#PendingPerm() ==# -1)

" ---- G. 无挂起时 ----
AgentPermAllow
let L = getbufline(bufnr('agent-shell-chat'), 1, '$')
let s:sep = index(L, '── input ──')
call s:Check('permopt_no_pending_hinted',
      \ len(filter(copy(L[max([0, s:sep - 3]) : s:sep - 1]), 'stridx(v:val, "当前没有挂起的权限请求") >= 0')) == 1)

" ---- H. Stop 时状态清空：挂起 → Stop → 重新起 → 注入前不该有残留 ----
call s:Check('permopt_in_turn_4', s:EnterWithPerm())
AgentStop
sleep 300m
AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if s:Chat() =~# 'session 建立成功' && agent_shell#session#Running() && agent_shell#session#SessionId() !=# '' | break | endif
endwhile
" 上一轮的选项不该残留：此刻无挂起，答复应提示
AgentPermAllow
let L = getbufline(bufnr('agent-shell-chat'), 1, '$')
let s:sep = index(L, '── input ──')
call s:Check('permopt_state_cleared_on_stop',
      \ len(filter(copy(L[max([0, s:sep - 3]) : s:sep - 1]), 'stridx(v:val, "当前没有挂起的权限请求") >= 0')) == 1)

if agent_shell#session#Running()
  AgentStop
endif
call writefile([printf('SUMMARY permopt: %d passed, %d failed', s:passed, s:failed)], s:out, 'a')
if s:failed > 0
  cquit 1
endif
cquit 0
