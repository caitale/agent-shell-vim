" smoke_real_ctx.vim — 真实 agent 冒烟：轮次取消 + 上下文注入（不进 CI，消耗 token）
" 用法：
"   vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "claude"' -S t/smoke_real_ctx.vim -c 'qa!'
"   vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "pi"'     -S t/smoke_real_ctx.vim -c 'qa!'
" 验证（2026-12-09 发 v0.3.0 前的真机确认）：
"   1. 上下文注入：claude 与 pi 都声明 embeddedContext → 都走 embed（resource 块），
"      桥是否接受该块形状并让 agent 读到内容
"   2. 轮次取消：真实桥收到 session/cancel 后以 stopReason=cancelled 收尾、
"      取消后到达的尾部 update 被容忍、会话保活
"   3. 取消后能否继续正常对话，且新一轮的 stopReason 不被取消状态污染
"
" 锚点规则（踩坑后定）：**一律用轮次号**（聊天窗里「stopReason=」行的个数），
" 不匹配 [AI]/[你] 之类的文本——那些会命中上一轮的残留内容。真实 claude 桥
" 不推 user_message_chunk，用户发的话在聊天窗里不回显，更不能拿它做锚点。
"
" 判定以 /tmp/agent_shell_smoke_ctx_result.txt 为准（vim -es 退出码不可靠）

let s:passed = 0
let s:failed = 0

function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' .. a:name], '/tmp/agent_shell_smoke_ctx_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' .. a:name], '/tmp/agent_shell_smoke_ctx_result.txt', 'a')
  endif
endfunction

" 记录性信息：不计入通过/失败数，不影响退出码
function! s:Note(msg) abort
  call writefile(['NOTE ' .. a:msg], '/tmp/agent_shell_smoke_ctx_result.txt', 'a')
endfunction

function! s:Chat() abort
  return join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
endfunction

" 已结束的轮次数（每轮结束恰好写一行「stopReason=」）
function! s:Turns() abort
  return len(split(s:Chat(), 'stopReason=')) - 1
endfunction

" 聊天窗总字符数——用来判断「agent 真的在产出」。
" 不能只数 [AI] 行：流式回复的续行不带前缀（首行是「[AI] ## 标题」，后面
" 几千字的正文都是裸行），只数带前缀的行会严重低估（实测量到 22 字符）
function! s:ChatLen() abort
  return len(s:Chat())
endfunction

" 等聊天窗字符量比 base 多出 at_least，或超时（确认新一轮真的在产出）
function! s:WaitGrowth(base, at_least, timeout_sec) abort
  let l:deadline = localtime() + a:timeout_sec
  while localtime() < l:deadline
    sleep 200m
    if s:ChatLen() - a:base >= a:at_least
      return 1
    endif
  endwhile
  return 0
endfunction

" 等到轮次数 >= want 或超时
function! s:WaitTurn(want, timeout_sec) abort
  let l:deadline = localtime() + a:timeout_sec
  while localtime() < l:deadline
    sleep 300m
    if s:Turns() >= a:want
      return 1
    endif
  endwhile
  return 0
endfunction

call writefile([], '/tmp/agent_shell_smoke_ctx_result.txt')

let s:preset = exists('g:agent_shell_smoke') ? g:agent_shell_smoke : 'claude'
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
" pi：NODE_OPTIONS shim 会干扰，清掉
let g:agent_shell_agents = {
    \ 'pi': {'cmd': ['env', '-u', 'NODE_OPTIONS', 'pi-acp']},
    \ 'claude': {'cmd': ['claude-agent-acp']},
    \ }
let g:agent_shell_registry_path = '/tmp/agent_shell_smoke_ctx_reg.json'
let g:agent_shell_cancel_timeout = 30000

execute 'AgentStart ' .. s:preset

" ---- 握手 ----
let s:deadline = localtime() + 90
let s:ok = 0
while localtime() < s:deadline
  sleep 200m
  if s:Chat() =~# 'session 建立成功'
    let s:ok = 1
    break
  endif
endwhile
call s:Check('handshake', s:ok)
if !s:ok
  call writefile(split(s:Chat(), "\n"), '/tmp/agent_shell_smoke_ctx_chat.txt')
  AgentStop
  cquit 1
endif

" ---- 1. 携带模式 ----
" claude 与 pi 都声明 agentCapabilities.promptCapabilities.embeddedContext
" → 都应自动判定为 embed。text 模式是给不声明该能力的桥准备的兜底，
" 两个内置 agent 都用不到（2026-12-09 真机实测；此前文档写「pi 走 text」
" 是错的——那次探测读的是顶层 promptCapabilities，拿成 null）
let s:mode = agent_shell#session#ContextModeName()
call s:Check('context_mode_embed_' .. s:preset, s:mode ==# 'embed')

" ---- 2. 上下文注入：agent 能否读出注入的内容 ----
" legacy 脚本里 `f(x) -> method()` 的 `->` 前不能有空格（E274）——拆开写
let s:ts = substitute(reltimestr(reltime()), '[^0-9]', '', 'g')
let s:canary = 'ZQ7-' .. strpart(s:ts, len(s:ts) - 6)
call writefile(['smoke canary line', 'CANARY=' .. s:canary, 'end of file'], '/tmp/agent_shell_smoke_ctx.txt')
let s:item = agent_shell#context#CollectFile('/tmp/agent_shell_smoke_ctx.txt')
call s:Check('collect_file_ok', !empty(s:item) && s:item.text =~# s:canary)
call agent_shell#session#AddContext(s:item)
call s:Check('ctx_added', len(agent_shell#session#PendingContext()) == 1)

AgentSend The attached file contains a line starting with CANARY=. Reply with only the exact value after CANARY=, nothing else.
let s:ok = s:WaitTurn(1, 150)
let s:chat1 = s:Chat()
call s:Check('ctx_turn_finished', s:ok)
call s:Check('ctx_agent_read_content', s:chat1 =~# '\[AI\].*' .. s:canary)
call s:Check('ctx_cleared_after_send', len(agent_shell#session#PendingContext()) == 0)
call s:Check('ctx_turn_no_error', s:chat1 !~# '\[ERR\]')

" ---- 3. 轮次取消 ----
" 发一个足够长的任务；等**这一轮**真的开始产出（聊天窗字符量明显增长）再取消
let s:base = s:ChatLen()
AgentSend Write a very long, detailed 1500-word story about a lighthouse keeper. Do not use any tools, just write.
" 等这一轮真的开始产出。记录性断言：模型可能长时间处于思考阶段不产出正文
" （claude 实测有一次 120s 内零输出）——这反映模型快慢而非插件对错，不计入
" 失败数；但它决定「打断进行中的输出」这一项本次有没有被覆盖到，必须记下来
let s:grew = s:WaitGrowth(s:base, 800, 150)
call s:Note(s:grew ? 'cancel_interrupted_live_output' : 'cancel_before_any_output（本次未覆盖到打断进行中输出）')
let s:len_at_cancel = s:ChatLen()
AgentCancel
call s:Check('cancel_requested', s:Chat() =~# '已请求取消')
let s:ok = s:WaitTurn(2, 60)
let s:chat2 = s:Chat()
call s:Check('cancel_turn_stopped', s:ok)
call s:Check('cancel_stop_reason', s:chat2 =~# '轮次已取消 stopReason=cancelled')
call s:Check('cancel_busy_cleared', !agent_shell#session#IsBusy())
call s:Check('cancel_no_error', s:chat2 !~# '\[ERR\]')
call s:Check('cancel_session_alive', agent_shell#session#Running() && agent_shell#session#SessionId() !=# '')
" 取消之后输出不该再继续明显增长——仅在取消时确实在产出才有验证意义
if s:grew
  sleep 2500m
  call s:Check('cancel_output_stopped', s:ChatLen() - s:len_at_cancel < 400)
endif

" ---- 4. 取消后继续对话（第 3 轮）----
AgentSend Reply with exactly the word: pong
let s:ok = s:WaitTurn(3, 150)
let s:chat3 = s:Chat()
call s:Check('after_cancel_turn_finished', s:ok)
" 第 3 轮的收尾行必须是「轮次结束 end_turn」，不是被残留的取消状态污染
let s:stops = split(s:chat3, "\n")->filter({_, l -> l =~# 'stopReason='})
call s:Check('after_cancel_exactly_three_turns', len(s:stops) == 3)
call s:Check('after_cancel_clean_end', len(s:stops) == 3 && s:stops[2] =~# '轮次结束 stopReason=end_turn')
" pong 必须出现在第 2 轮收尾行之后（第 3 轮的回复里）
let s:tail = strpart(s:chat3, strridx(s:chat3, 'stopReason=cancelled'))
call s:Check('after_cancel_pong', s:tail =~# '\[AI\].*pong')

call writefile(split(s:chat3, "\n"), '/tmp/agent_shell_smoke_ctx_chat.txt')
AgentStop

call writefile([printf('SUMMARY %s: %d passed, %d failed, canary=%s, mode=%s', s:preset, s:passed, s:failed, s:canary, s:mode)], '/tmp/agent_shell_smoke_ctx_result.txt', 'a')
if s:failed > 0
  cquit 1
endif
qa!
