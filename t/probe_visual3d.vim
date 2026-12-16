" 五审探针（手动，不进 run.sh）：M1 误翻转路径的可触达性
"   用真实插件的 StreamChunk + Log 回放「围栏开着时被日志打断」的到达顺序
"   跑法（仓库根）：mkdir -p /tmp/asv3 && vim -Nu NONE -n -es -S t/probe_visual3d.vim -c 'qa!'
"   输出：/tmp/asv3/p4.out
set nomore
let s:out = '/tmp/asv3/p4.out'
let s:rows = []
function! P(s)
  call add(s:rows, a:s)
endfunction
set rtp^=/Users/tale/workspace/vim/agent-shell-vim
runtime! plugin/agent-shell.vim
call agent_shell#render#Open('right')
let s:b = bufnr('agent-shell-chat')

" 场景：agent 先写正文 + 开围栏 + 两行代码（流式块开着、in_code 为真），
" 然后 usage_update / tool_call 打断（走 EndStream），之后 agent 继续：
" 再来一行代码、闭合围栏、正文。
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "intro\n```python\nprint(1)\n"}})
call P('--- after chunk 1 ---')
for l in getbufline(s:b, 1, '$')
  call P('  [' . l . ']')
endfor
call agent_shell#render#Update({'sessionUpdate': 'usage_update', 'usage': {'inputTokens': 1, 'outputTokens': 2}})
call P('--- after usage_update (EndStream) ---')
for l in getbufline(s:b, 1, '$')
  call P('  [' . l . ']')
endfor
call agent_shell#render#Update({'sessionUpdate': 'agent_message_chunk', 'content': {'text': "print(2)\n```\nafter\n"}})
call P('--- after chunk 2 (新流式块) ---')
for l in getbufline(s:b, 1, '$')
  call P('  [' . l . ']')
endfor
call writefile(s:rows, s:out)
qall!
