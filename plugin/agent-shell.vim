vim9script
# agent-shell.vim — 插件入口：命令定义与配置读取（无逻辑，逻辑在 autoload/agent_shell/）
#
# 命令：
#   :AgentStart [preset]   启动 agent（默认 mock）并握手
#   :AgentPick             交互选择 agent 并启动（运行中标记；换 agent 自动先停）
#   :AgentStop             停止 agent
#   :AgentOpen [right|bottom]  打开聊天窗口（默认 bottom；g:agent_shell_layout 可改默认）
#   :AgentSend <text>      发送一条 prompt（headless/脚本友好）
#   :AgentPermAllow        答复挂起的权限请求：允许
#   :AgentPermReject       答复挂起的权限请求：拒绝
#
# 配置（均可在 vimrc 设置）：
#   g:agent_shell_agents   自定义 agent 表 {name: {cmd: [...], desc: '...'}}，
#                          与内置同名时用户定义优先
#   :AgentSteer [text]    轮次中转向（M-CR 同效；带参直发）
#   :AgentReplay <file>    回放 JSONL 流量样本（零 token 回归测试）
#   :AgentCancel           取消当前轮次（会话保活；normal 态 <C-c> 同效）
#   :AgentAddFile [path]   注入文件到待发上下文（无参=当前 buffer）
#   :AgentAddSelection     注入 visual 选区到待发上下文
#   :AgentAddDiagnostic [line|buffer]  注入 quickfix 诊断（默认光标行）
#   :AgentContextList / :AgentContextRemove N / :AgentContextClear  待发上下文管理
#
# 配置（均可在 vimrc 设置）：
#   g:agent_shell_agents   自定义 agent 表 {name: {cmd: [...], desc: '...'}}，
#                          与内置同名时用户定义优先；可选 context_mode: 'embed'|'text'
#                          声明上下文携带模式（缺省按握手能力，未声明则 text）
#   g:agent_shell_verbose  非 0 时透传 agent stderr 到聊天 buffer（排障用；按内容分级）
#   g:agent_shell_debug    非空时为原始 JSONL 落盘路径（协议排障/回放）
#   g:agent_shell_layout   窗口布局默认值：'bottom'（默认）| 'right'
#   g:agent_shell_right_width  right 布局宽度（默认 46）
#   g:agent_shell_bottom_height bottom 布局高度（默认 12）
#   g:agent_shell_highlight    非 0 启用消息类型高亮（默认开启，0 关闭）
#   g:agent_shell_colors  语义着色的颜色来源：'builtin'（默认，插件自带深 / 浅两套配色）
#                          | 'theme'（链接到 colorscheme 的通用高亮组）| 'none'（不着色）
#   g:agent_shell_diff_auto    非 0 时 edit 完成自动打开 vimdiff 审查（默认 0）
#   g:agent_shell_diff_chain   非 0 时审查完自动跳下一待审查项（默认 0）
#   g:agent_shell_registry_path  会话登记表路径（默认 ~/.cache/agent-shell-vim/sessions.json）
#   g:agent_shell_queue_max     prompt 队列上限（默认 5）
#   g:agent_shell_no_tab_map    非 0 时不注册输入区 Tab 补全映射（completefunc 仍可用）
#   g:agent_shell_cancel_timeout  取消超时毫秒（默认 8000；超时提示可重试/强制停止）
#   g:agent_shell_context_max_bytes  单个上下文附件字节上限（默认 262144）
#   g:agent_shell_replay_timeout  切换会话后等待加载响应的毫秒数（默认 3000）

# :colorscheme 对高亮组是破坏性的（直接色值被清、非 default 链接被清、带 default 链接历史的
# 组被还原）——builtin-colors design D3。聊天窗开着时三档都重做；augroup 防重载时重复注册
augroup AgentShellColorScheme
  autocmd!
  autocmd ColorScheme * call agent_shell#render#OnColorScheme()
augroup END

# 踩坑规避（spike 实证）：命令定义一律 command! X call Func()，
# 禁止 lambda 内联（静默 no-op）；命令名与函数名解耦（E117）。
# 注意：import autoload 的符号在命令执行时才解析首次加载；命令体引用
# 模块前必须已 import（此处三条 import 在命令定义前执行）。
import autoload '../autoload/agent_shell/session.vim'
import autoload '../autoload/agent_shell/render.vim'
import autoload '../autoload/agent_shell/presets.vim'
import autoload '../autoload/agent_shell/diff.vim'
import autoload '../autoload/agent_shell/sessions.vim'
import autoload '../autoload/agent_shell/complete.vim'
import autoload '../autoload/agent_shell/replay.vim'
import autoload '../autoload/agent_shell/context.vim'

def DiffStatusEcho()
  for e in diff.Status()
    echom $'[{e.state}] {e.path} ({e.status})'
  endfor
enddef

command! -nargs=? -complete=custom,AgentShellPresetComp AgentStart call session.Start(<q-args>)
command! AgentPick call session.Pick()
command! -nargs=? AgentDiffReview call diff.Review(<q-args> != '' ? str2nr(<q-args>) : -1)
command! AgentDiffAccept call diff.Accept()
command! AgentDiffReject call diff.Reject()
command! AgentDiffNext call diff.Next()
command! AgentDiffStatus call DiffStatusEcho()
command! AgentStop call session.Stop()
command! -nargs=? AgentOpen call render.Open(<q-args>)
command! -nargs=1 AgentSend call session.SendPromptText(<q-args>)
command! AgentPermAllow call session.PermAllow()
command! AgentPermReject call session.PermReject()
command! AgentSessionList call sessions.ListSessions()
# -bang（defer-switch-until-idle）：<bang> 展开成字面的 ! 或空串，**不能直接当实参**
# （不带 ! 是 E119、带 ! 是 E15）——实测正确写法是 '<bang>' ==# '!' ? 1 : 0
command! -nargs=? -bang AgentSessionLoad call sessions.LoadDispatch(<q-args>, '<bang>' ==# '!' ? 1 : 0)
command! -bang AgentSessionNew call sessions.NewSession('<bang>' ==# '!' ? 1 : 0)
command! AgentSessionCurrent call sessions.ShowCurrent()
command! AgentQueueClear call session.QueueClear()
command! AgentUsage call session.ShowUsage()
command! -nargs=? AgentMode call sessions.ModeDispatch(<q-args>)
command! AgentConfig call session.ShowConfig()
command! -nargs=1 AgentImage call session.AttachImage(<q-args>)
command! -nargs=? AgentSteer call sessions.SteerDispatch(<q-args>)
command! -nargs=1 AgentReplay call replay.RunAndReport(expand(<q-args>))
# 轮次取消（add-context-and-cancel）
command! AgentCancel call session.Cancel()
# 上下文注入——依赖调用时的编辑窗口上下文（当前 buffer/光标行/选区标记）。
# 三个都带 -range：visual 模式按 ':' 会自动加 '<,'> 范围，不声明 -range 直接
# E481「No range allowed」（实测踩坑——visual 里用映射调用必炸）。范围本身
# 不消费，选区仍从 '< '> 标记读
command! -nargs=? -range=0 -complete=file AgentAddFile call context.AddFile(<q-args>)
command! -range=0 AgentAddSelection call context.AddSelection()
command! -nargs=? -range=0 -complete=custom,AgentShellDiagScope AgentAddDiagnostic call context.AddDiagnostic(<q-args>)
# 待发上下文管理
command! AgentContextList call session.ListContext()
command! -nargs=1 AgentContextRemove call session.RemoveContext(str2nr(<q-args>))
command! AgentContextClear call session.ClearContext()

def g:AgentShellDiagScope(_arglead: string, _1: string, _2: number): string
  return "line\nbuffer"
enddef

# preset 名补全（转发到 presets 模块；解耦命名避免 E117）
def g:AgentShellPresetComp(arglead: string, _1: string, _2: number): string
  import autoload '../autoload/agent_shell/presets.vim'
  return presets.Names()->join("\n")
enddef
