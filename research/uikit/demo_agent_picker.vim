vim9script
# demo_agent_picker.vim — 基于 uikit 框架的上层插件 demo
# 场景：ACP 客户端里选 agent + 输入 prompt 的真实 UI 流程
# 运行：vim --not-a-term -Nu NONE -n -S demo_agent_picker.vim

import './uikit.vim' as uikit

var record = {agent: '', prompt: '', cancelled: false}

def OnAgentSelected(i: number, t: string)
  record.agent = t
  # 选完 agent，接着弹输入框（组件级联）
  var m = uikit.Input({
    prompt: t .. '> ',
    on_submit: (txt) => OnPromptSubmit(txt),
    on_cancel: (txt) => OnFlowCancel(txt),
  })
  # 模拟用户输入 "hello acp" 并回车
  for c in split('hello acp', '\zs')
    m.key(c)
  endfor
  m.key("\<CR>")
  sleep 30m
enddef

def OnPromptSubmit(txt: string)
  record.prompt = txt
enddef
def OnFlowCancel(txt: string)
  record.cancelled = true
enddef

# ---- 主流程：Menu 选 agent → 级联 Input ----
var picker = uikit.Menu({
  lines: ['claude-code', 'gemini-cli', 'opencode'],
  on_select: (i, t) => OnAgentSelected(i, t),
  on_close: (r) => 0,
})
# 模拟用户选第 2 项（gemini-cli）
popup_close(picker.winid(), 2)
sleep 80m

writefile([
  'agent=' .. record.agent,
  'prompt=' .. record.prompt,
  'cancelled=' .. string(record.cancelled),
], '/tmp/uikit_demo_out.txt')
qall!
