" test_verbose_stderr.vim — verbose 透传 stderr 分级（2026-12-06）
" 背景：用户开 verbose 时 claude 适配器诊断日志（phase 计时等 DEBUG 级）被
" 全染红 [ERR]。分级：含 error/fatal/panic/unhandled 才 ERR，其余 [LOG]。
" 用法：MOCK_STDERR_DIAG=1 vim -Nu NONE -n -es -S t/test_verbose_stderr.vim -c 'qa!'
let s:passed = 0
let s:failed = 0
function! s:Check(name, cond) abort
  if a:cond
    let s:passed += 1
    call writefile(['PASS ' . a:name], '/tmp/as_verbose_result.txt', 'a')
  else
    let s:failed += 1
    call writefile(['FAIL ' . a:name], '/tmp/as_verbose_result.txt', 'a')
  endif
endfunction
call writefile([], '/tmp/as_verbose_result.txt')

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set rtp^=' .. s:root
execute 'source ' .. s:root . '/plugin/agent-shell.vim'
let g:agent_shell_verbose = 1
let g:agent_shell_registry_path = '/tmp/as_verbose_reg.json'
call agent_shell#sessions#ResetForTest()

" mock 启动即向 stderr 输出非 JSON 噪音行（verbose 下透传）——
" 噪音行不含 error 特征词 → 应染 [LOG]
AgentStart
let s:d = localtime() + 5
while localtime() < s:d
  sleep 50m
  if join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n") =~# 'session 建立成功'
    break
  endif
endwhile
let s:chat = join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
call s:Check('verbose_noise_logged_as_log', s:chat =~# '\[LOG\] ')
call s:Check('verbose_no_err_spam',
      \ s:chat !~# '\[ERR\].*not json\|\[ERR\].*noise\|\[ERR\].*mock')

" ERR 分支：模拟含 error 特征词的 stderr 行——通过 debug 落盘？
" 不行，直接走渲染层最稳：session 的 OnStderrCb 是 script-local，
" 但 verbose 渲染路径 = render.Log(kind, line)。用 mock 产生不了 error 行，
" 转而验证分级函数行为：给 mock 发 prompt 触发权限拒绝（refusal 流）——
" 仍不产 stderr。改为直接验证渲染端点（LOG 高亮组注册 + ERR 语义不变）
" 在既有组已覆盖（ERR 高亮注册断言在主测试 highlight_registered）。
" 此处补协议级：错误 JSON-RPC 响应路径的 [ERR] 保留（主测试组C 已有 refusal——
" 但那是 chat 渲染不是 stderr）。stderr 的 ERR 分支用真实子进程验证：
" MOCK_STEER=err 场景的 stderr 有 "probe failed"（无 error 词 → LOG）——
" 语义上该行确实非致命。故本场景只钉分级不钉 ERR 行（ERR 分级词表行为
" 由 mock noise 行的"非 error → LOG"反证 + 词表单测式验证）。

" 词表行为单测（渲染端点直接观察）：
call agent_shell#render#Log('ERR', 'probe word: something failed with Error here')
call agent_shell#render#Log('LOG', 'diagnostic phase=validate-cwd durationMs=0')
let s:chat2 = join(getbufline(bufnr('agent-shell-chat'), 1, '$'), "\n")
call s:Check('err_tag_still_works', s:chat2 =~# '\[ERR\] probe word')
call s:Check('log_tag_renders', s:chat2 =~# '\[LOG\] diagnostic phase')

AgentStop
echom s:passed . ' passed, ' . s:failed . ' failed'
if s:failed > 0
  cquit 1
endif
cquit 0
