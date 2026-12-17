# agent-shell.vim

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Vim](https://img.shields.io/badge/Vim-9.1%2B-019833?logo=vim)](https://www.vim.org)
[![CI](https://github.com/caitale/agent-shell-vim/actions/workflows/test.yml/badge.svg)](https://github.com/caitale/agent-shell-vim/actions/workflows/test.yml)

**为狭义 Vim（9.1+）实现 ACP（Agent Client Protocol）客户端**——像 Zed / Emacs agent-shell / Neovim agentic.nvim 那样，在编辑器内与任意 ACP agent（Claude Code、pi coding agent、Gemini CLI 等）对话。

- 纯 vim9script，零外部依赖（仅 Vim 内建 `job_start` / `json_encode`）
- 不做 Neovim 兼容（Neovim 用户推荐 [agentic.nvim](https://github.com/carlos-algms/agentic.nvim) 或 [hermes.nvim](https://github.com/Ruddickmg/hermes.nvim)）
- 协议闭环经三 agent 实测：mock / claude-agent-acp / pi（@geohar/pi-acp 桥）

## 演示

一段与 Claude Code 的日常协作（选 agent + 右侧聊天窗 + 改动审查 + 中途转向）：

```vim
:AgentPick               " 交互选 agent（数字选择；换 agent 自动先停后启）
:AgentStart claude       " 或直接启动 claude 桥（preset 可自定义命令）
:AgentOpen right         " 右侧打开聊天窗口

" ── 输入区写入 ──────────────────────────────
" 帮我把 README 的安装章节补充 vim 8 的降级说明
" <CR> 发送 → agent 流式回复（视图自动跟随滚底，上翻即停、G 回底恢复）；
" 修改文件后 TOOL 折叠块出现（待审查）标记

d                         " 光标在折叠块上按 d → 新 tab vimdiff 审查
]a                        " 接受改动（✓ 标记，回到聊天）

" agent 跑偏了？轮次进行中直接写输入区按 <M-CR>：
" 不改安装章节了，改为补一条 FAQ 条目
" ↪ [STEER] 已注入当前轮次——agent 立即改变方向（claude 桥实测生效）

:AgentUsage               " 查看 token 累计（in/out 或总量口径）
:AgentSessionList         " 列出历史会话，:AgentSessionLoad 2 恢复上下文
```

首次试用建议先用内置 mock（零 token）：`:AgentStart` + `:AgentOpen`，体验输入区/权限流/改动审查的完整闭环。

## 安装

```vim
" vim-plug
Plug 'caitale/agent-shell-vim'
" 或 minpac / 内建 packages：标准 plugin/ + autoload/ 布局均可
```

要求：Vim 9.1+，`+job`（huge 版默认有）；mock agent 另需 python3。

## 快速开始

```vim
:AgentStart          " 启动默认 preset（mock）并握手
:AgentPick           " 交互选择 agent（数字选择；运行中标记；换 agent 自动先停）
:AgentOpen right     " 右侧垂直分割打开聊天窗口（默认 bottom 底部分割）
" 聊天 buffer 尾部是常驻输入区（── input ── 分隔线之下）：
"   多行编辑后按 <CR> 发送（normal/insert 模式均可）
"   换行方式：粘贴多行，或 insert 模式 <C-V><CR>
"   发出的消息立即以 [你] 回显在聊天里（多行按行显示）——不依赖 agent 推回
" 权限请求到达后按 y（允许）/ n（拒绝）
:AgentSend hello     " 脚本化发送（不经输入区）
:AgentCancel         " 取消当前轮次（会话保活；normal 态 <C-c> 同效）
:AgentAddSelection   " visual 选区一键入上下文（文件/诊断见「上下文注入」章节）
:AgentStop
" 推荐映射：nnoremap <leader>ap :AgentPick<CR>
```

## 改动审查（M2）

agent 修改文件后，改动进入待审查队列，聊天中的 TOOL 折叠块显示状态标记（待审查 / ✓ / ✗）：

```vim
:AgentOpen            " 有新改动后，在 TOOL 折叠块上按 d 打开 vimdiff 审查
                      "   审查 tab 内：]a 接受、]r 拒绝、]n 下一项
:AgentDiffReview      " 打开第一个待审查项（或 :AgentDiffReview 2 指定序号）
:AgentDiffAccept      " 接受：保持文件现状（agent 的修改生效）
:AgentDiffReject      " 拒绝：文件恢复为改动前内容（校验一致才写回）
:AgentDiffNext        " 跳到下一个待审查项
:AgentDiffStatus      " 列出全部审查条目与状态
```

注意：拒绝是本地回滚，agent 上下文仍认为修改成功——请在其后的对话中告知它（聊天中也会有提示行）。文件在拒绝前若已被再次修改（与 newText 不一致），插件会拒绝写回并警告，转人工处理。

## 生产力特性（M4）

```vim
" 输入区补全：@ 文件路径 / 行首 / 斜杠命令（Tab 或 <C-X><C-U> 呼出；
" Tab 映射可用 g:agent_shell_no_tab_map=1 关闭）
" prompt 队列：busy 时发送自动排队（上限 g:agent_shell_queue_max，默认 5），
"            轮次结束依序自动发送；:AgentQueueClear 清空
:AgentUsage             " 累计 token（in/out 分别累计；agent 只给总量时按总量口径）
:AgentMode [mode]       " 列出/切换权限模式（default/plan/auto/…，agent 提供时）
:AgentConfig            " 查看会话配置（模型只读展示——无标准切换 RPC）
:AgentImage <path>      " 挂图片附件（png/jpg/webp ≤2MB），随下次发送
```

状态行会显示 busy 旋转指示与累计 token 简报。

## 取消轮次

```vim
:AgentCancel             " 取消当前轮次（聊天窗口 normal 态按 <C-c> 同效）
```

agent 停止后轮次以 `stopReason=cancelled` 收尾，**会话保活**——可继续发送下一条。挂起的权限请求随取消一并撤销（以 `cancelled` 结果答复，规范要求）。取消不是即时的：发出到 agent 实际停止之间 busy 指示保持，请等「轮次已取消」。

agent 不响应时（默认 8 秒超时，`g:agent_shell_cancel_timeout` 可调）提示可重试或 `:AgentStop` 强制停止——不自动杀进程（会丢会话状态）。insert 模式下 `<C-c>` 保持原生「中断输入」语义，不触发取消。

## 上下文注入

把代码上下文作为附件带进对话——不用复制粘贴，也不用 `@` 文件路径让 agent 自己去读：

```vim
:AgentAddFile [path]         " 注入文件全文（无参 = 当前 buffer 的当前内容，含未保存修改）
:AgentAddSelection           " 注入 visual 选区（visual 模式下直接用，自动带范围）
:AgentAddDiagnostic [line|buffer]  " 注入 quickfix 诊断（默认光标行；buffer = 整个文件）
:AgentContextList            " 查看待发上下文
:AgentContextRemove N        " 按序号移除
:AgentContextClear           " 清空

" 推荐映射（在代码窗口用；别在聊天窗口里调——没有文件/选区上下文）
xnoremap <silent> <leader>as :AgentAddSelection<CR>            " 注入选区
nnoremap <silent> <leader>af :AgentAddFile<CR>                " 注入当前文件
nnoremap <silent> <leader>ad :AgentAddDiagnostic<CR>          " 注入光标行诊断
nnoremap <silent> <leader>aD :AgentAddDiagnostic buffer<CR>   " 注入整个文件的诊断
nnoremap <silent> <leader>ac :AgentContextClear<CR>           " 清空待发区
nnoremap <silent> <leader>ar :AgentContextRemove 1<CR>        " 移除第 1 项（序号按需改）
```

取消不需要映射：聊天窗口 normal 态按 `<C-c>`，或 `:AgentCancel`。想在代码窗口里也能取消，可以自己加 `nnoremap <leader>ax :AgentCancel<CR>`。

典型用法：`V` 选中一段代码 → `<leader>as` → 切到聊天窗写一句「这段为什么慢」→ `<CR>`。注入的内容进入**待发区**（聊天 buffer 里的 `[CTX]` 列表），随下一次发送携带，不单独触发轮次——只带附件不打字也可以直接发送。

几个容易踩的点：

- **先启动 agent 再注入**：握手成功会新建会话，之前的待发上下文会被清空（有提示）
- **`:AgentAddFile` 无参读的是 buffer 当前内容**，不是磁盘文件——改了没保存也能带上（标签标「（未保存）」，agent 知道这不是磁盘版本）。给路径则读磁盘
- **`:AgentAddDiagnostic` 默认只取光标所在的那一行**。要整个文件的诊断用 `buffer`
- **在 visual 模式里用诊断映射，取的仍然是光标停的那一行**，不是整个选区。选中多行并不会把多行的诊断都带上——要整份文件的诊断请用 `buffer`
- 诊断只读 quickfix（ALE / vim-lsp / CoC 都支持）。如果你的插件把诊断放在 loclist 里，先 `:copen` 转换
- `:AgentContextList` 的输出写在聊天窗口里，在代码窗口执行后要切过去看

附件在**成功提交**时才清空：因队列满、agent 不支持转向、能力探测失败而未发出的请求，附件保留在待发区不丢。

携带模式（`preset.context_mode`，缺省按握手能力自动判定）：

| 模式 | 形态 | 适用 |
|---|---|---|
| `embed`（claude、pi 默认） | ACP resource 块 `{type:'resource', resource:{uri, mimeType, text}}` | 握手声明 `agentCapabilities.promptCapabilities.embeddedContext` 的桥——claude-agent-acp 与 pi-acp 都声明 |
| `text`（兜底） | `<attached:标签>` 包裹的文本块 | 未声明该能力的桥——任何能收文本的 agent 都能用 |

诊断走 quickfix 通用路径（ALE / vim-lsp / CoC 等都会 populate）：条目需有行号，失效条目自动过滤。诊断在 loclist 里的插件首版不支持，需先 `:copen` 转换。单个附件上限 256KB（`g:agent_shell_context_max_bytes`），超限截断并标注原大小。

## 中途转向 steering（M5）

```vim
" 聊天窗口按 <M-CR>（normal/insert）或 :AgentSteer <text> ——轮次进行中改方向
" claude 桥：立即注入当前轮次（mid-turn 实测生效）；空闲时桥自起轮次
" pi 桥：自动降级为服务端排队语义（agent 端排队，当前轮完成后执行）
```

能力探测自动进行（initialize `_meta` 声明或首次使用时探测；连续失败自动收敛）。
终端注意：`<M-CR>` 多数终端直接可用；tmux 需 `set -s xterm-keys on`（详见 README 附录）。
preset 可显式声明：`{'cmd': [...], 'steering': 'native'|'queued'|'none'}`。

三桥支持简表：claude=立即注入（mid-turn 实测生效）/ pi=服务端排队 / mock=测试基准。
**双队列交错**：queued 语义下用 `<CR>` 排的客户端队列与 `<M-CR>` 走的桥端排队会交错发送（顺序仍正确，FIFO 兜底）；介意顺序时先用 `:AgentQueueClear`。

## 附录：`<M-CR>` 终端兼容

- 多数终端（iTerm2/Terminal.app/Alacritty/wezterm）：Alt+CR 直接可用
- tmux：`set -s xterm-keys on`（否则 M-CR 可能被吃）
- SSH 嵌套场景建议本地 Vim 或确认转义链路

## 会话管理（M3）

```vim
:AgentSessionList       " 列出 agent 的历史会话（[SESS] 序号行，含标题/时间/目录）
:AgentSessionLoad       " 无参：恢复最近登记的会话（agent 未运行时按登记 preset 自动启动）
:AgentSessionLoad 2     " 按列表序号恢复
:AgentSessionNew        " 在当前 agent 内新建会话（切换全新上下文）
:AgentSessionLoad! 2    " 轮次进行中也不放弃：登记「待切换」，本轮（及排队的消息）跑完后自动切
:AgentSessionNew!       " 同上，轮次结束后新建会话
:AgentSessionLoad cancel " 取消待切换
:AgentSessionCurrent    " 显示当前 preset / sessionId / 标题
```

切换在同一 agent 进程内完成（`session/load` / `session/new`），不重启进程。切换后聊天窗只加一行「已恢复会话」——agent 处理加载请求时会重推整段历史，这些回放不再重复显示；agent 侧的上下文是完整的，只是客户端不重显示。轮次进行中不能切换（提示稍后再试）。加载响应迟迟不来时，3 秒后结束回放抑制（`g:agent_shell_replay_timeout` 可调）。

会话登记表持久化在 `~/.cache/agent-shell-vim/sessions.json`（`g:agent_shell_registry_path` 可改）：记录 preset/sessionId/标题/目录，**按工作目录隔离**（每个目录 LRU 20 条）。多个 Vim 并发使用时互不覆盖——每次写入只动自己目录的条目。无参 `:AgentSessionLoad` 恢复的是**当前工作目录**最近的一条；当前目录没有登记的会话时，提示里会说清楚（别的目录的会话用 `:AgentSessionList` 找）。失效条目在 load 失败时自动清除。

历史区请勿手改（行以 `[` 开头受发送防线保护，改了只影响显示不影响协议）。

### 与终端里的 agent 互通会话

会话是 agent 自己存的，插件和终端里的 CLI 读的是同一份。**终端里聊到一半，可以在 Vim 里接着聊；反过来也行**（claude 与 pi 双向均已真机验证）。

**终端 → Vim**：

```vim
:AgentSessionList       " 终端里开的会话也在列表里（标题是首条消息）
:AgentSessionLoad 3     " 恢复它，接着聊
```

**Vim → 终端**：`:AgentSessionCurrent` 查看当前会话 id，然后在同一目录下：

```sh
claude --resume <session-id>
pi --session <session-id>
```

两桥的列表范围不同：claude 的列表跨所有目录、按时间混排；pi 只列**当前目录**的会话——在别的目录终端里开的会话，要先 `:cd` 过去才列得到。

## 内置 preset

| preset | 启动命令 | 凭证 | 说明 |
|---|---|---|---|
| `mock` | `python3 <plugin>/t/mock_agent.py` | 无 | 协议闭环测试基准，随插件分发 |
| `claude` | `claude-agent-acp` | claude CLI 自管 | `npm i -g @agentclientprotocol/claude-agent-acp` |
| `pi` | `pi-acp` | pi 自管 | `npm i -g @geohar/pi-acp`；需 pi 1.1+ |

## 自定义 agent

任意 ACP agent 一行接入（同名覆盖内置）：

```vim
let g:agent_shell_agents = {
  \ 'gemini': {'cmd': ['gemini', '--experimental-acp'], 'desc': 'Gemini CLI'},
  \ 'pi':    {'cmd': ['env', '-u', 'NODE_OPTIONS', 'pi-acp'], 'desc': 'pi（NODE_OPTIONS shim 环境）'},
  \ }
:AgentStart gemini
```

### 排障：`No such file or directory`

`:AgentStart` 报 `env: xxx: No such file or directory` 或 `executing job failed` 时，几乎都是 **Vim job 继承的 PATH 找不到 agent**（典型：agent 用与终端不同的 npm prefix 安装、或 GUI 启动的 Vim 继承不到 shell 的 PATH）。前置确认：

```sh
command -v pi-acp claude-agent-acp   # 终端找得到 ≠ Vim 找得到
```

修法是在 preset 命令前用 `env` 补 PATH（注意 npm 的 agent 多为 `#!/usr/bin/env node`，**node 所在 bin 目录也要一并进 PATH**）：

```vim
let s:nodebin = '/path/to/npm-prefix/bin'   " 含 node 与 agent 两者的 bin 目录
let g:agent_shell_agents = {
  \ 'claude': {'cmd': ['env', 'PATH=' . s:nodebin . ':' . $PATH, 'claude-agent-acp']},
  \ 'pi':    {'cmd': ['env', 'PATH=' . s:nodebin . ':' . $PATH, '-u', 'NODE_OPTIONS', 'pi-acp']},
  \ }
```

进一步排查：`let g:agent_shell_verbose = 1` 透传 agent stderr，`let g:agent_shell_debug = '/tmp/acp.jsonl'` 落盘原始 JSONL。

## 配置

| 变量 | 作用 | 默认 |
|---|---|---|
| `g:agent_shell_agents` | 自定义 preset 表（上） | `{}` |
| `g:agent_shell_verbose` | 非 0 透传 agent stderr（按内容分级：含 error/fatal 等特征词标 `[ERR]`，诊断日志标 `[LOG]`） | 0 |
| `g:agent_shell_debug` | 非空时原始 JSONL 双向落盘路径 | `''` |
| `g:agent_shell_layout` | 窗口布局：`'bottom'` \| `'right'` | `'bottom'` |
| `g:agent_shell_right_width` | right 布局宽度（列） | 46 |
| `g:agent_shell_bottom_height` | bottom 布局高度（行） | 12 |
| `g:agent_shell_highlight` | 消息类型高亮开关（关掉时整行语义着色、日志分层与折叠标记隐藏一并关闭） | 1 |
| `g:agent_shell_colors` | 语义着色的颜色来源：`'builtin'` 插件自带深 / 浅两套配色 \| `'theme'` 链接到 colorscheme 的通用高亮组 \| `'none'` 不着色 | `'builtin'` |
| `g:agent_shell_diff_auto` | edit 完成自动打开 vimdiff 审查 | 0 |
| `g:agent_shell_diff_chain` | 审查完自动跳下一待审查项 | 0 |
| `g:agent_shell_registry_path` | 会话登记表路径（按工作目录隔离，多 Vim 共用） | `~/.cache/…/sessions.json` |
| `g:agent_shell_queue_max` | prompt 队列上限 | 5 |
| `g:agent_shell_no_tab_map` | 不注册输入区 Tab 补全映射 | 0 |
| `g:agent_shell_cancel_timeout` | 取消超时毫秒（超时后提示可重试/强制停止） | 8000 |
| `g:agent_shell_context_max_bytes` | 单个上下文附件字节上限（超限截断） | 262144 |
| `g:agent_shell_replay_timeout` | 切换会话后等待加载响应的毫秒数（超时后结束回放抑制，防止吞掉后续消息） | 3000 |

UI 说明：轮次进行中聊天窗口状态行显示旋转 busy 指示；工具调用渲染为折叠块（自定义 marker `«as»`，`zo/zc` 开合；标记默认隐藏，折叠块摘要行末尾不再露出 `«as»1`）。聊天窗口视图默认跟随最新内容（流式输出自动滚动到底）；上翻阅读历史即暂停跟随，`G` 回到底部自动恢复。待发上下文以 `[CTX]` 列表呈现在聊天 buffer，随下次发送携带。

### 视觉分层

聊天窗口按**语义**给整行着色，一眼分清谁在说话。颜色来源由 `g:agent_shell_colors` 决定，默认 `'builtin'`——插件自带一套配色（深色 / 浅色背景各一套），保证重要层、用户消息、agent 回答、工具摘要行两两不同色，不依赖主题：

| 内容 | 呈现 |
|---|---|
| 你的消息、agent 的回答 | 各自一种颜色；回答的续行与首行同色，到下一个标签行 / 工具块 / 分隔线为止 |
| 思考标记行（`[AI] …（思考中）`） | 与回答不同的颜色 |
| 工具块摘要行（`▸ TOOL …`） | 单独一种颜色 |
| 日志 | 分三层：**重要**（`ERR` `PERM` `DIFF` `SESS`——错误、权限、改动待审查、会话切换）醒目；**普通**（`STEER` `QUEUE` `CTX` `IMG` `MODE` `RPLY` `CFG` `UI` `PLAN`）居中；**噪音**（`ACP` `USE` `CMD` `LOG`——协议细节、用量）暗色。17 种级别没有一种是默认色 |
| 轮次边界 | 每轮结束（含你取消的那一轮）后一条 `──────`；发送失败 / 出错 / `:AgentStop` 中断不加分隔线 |
| agent 的计划 | 每条 entry 一行：`✔` 已完成 / `▶` 进行中 / `○` 未开始 |
| 回答里的围栏代码块 | 围栏内的行加 `│ ` 前缀并换底色，围栏行本身不带。**不做按语言的语法高亮** |

几点说明：

- 代码前缀 `│ ` 是 buffer 文本的一部分（缩进靠它实现）——这是「着色只作用于显示」的唯一例外，复制聊天内容时代码行会带前缀。
- 围栏没闭合时，之后的回答行都会带前缀，直到这一轮结束（与 markdown 渲染器的行为一致）。
- 回答被 usage / 工具调用打断后继续输出的代码块仍能正确识别闭合。

**颜色的来源**（`g:agent_shell_colors`）：

- `'builtin'`（默认）：插件自带配色。深色一套取自 Rosé Pine 色板，浅色一套是同色相加深；`cterm` 与 `gui` 都定义，256 色与真彩色终端均可读；深 / 浅按当前 `background` 选，随 `:colorscheme` 切换或重新打开聊天窗口时生效（单独 `:set background=` 不触发重选）。它**不保证与你的代码高亮协调**——这是「不跟随主题」的固有代价。
  四个主角色各占一个色相象限、**两两可辨识**（用户消息青、工具行绿、权限红且加粗、回答中性）——判定是一条可计算的规则（颜色距离 ≥ 40，真彩与 256 色、深 / 浅都过），由测试在运行时把关，不靠人眼审。v0.8.1 起生效；相对 v0.8.0，用户消息色与工具行色**互换**了（青给了用户、绿给了工具）——v0.8.0 的两对颜色色相只差 10° 与 4°，肉眼看着是同一个颜色。
- `'theme'`：链接到 Vim 的通用高亮组（`String` / `Comment` / `WarningMsg` …），具体色值由 colorscheme 决定——即 v0.7.0 的行为。注意有些主题下会撞色：Rosé Pine Moon 的 `WarningMsg` 与 `String` 同为金黄，权限请求就混在回答里。
- `'none'`：不着色，全部默认色。
- 取值非法（如 `0`、`'rainbow'`）按 `'builtin'` 处理并提示一次。切换 `:colorscheme` 后三档都会重新应用，不丢色。

**尚未在真实 agent 上验证**：agent 的计划多行与围栏代码块——两个真实桥（claude-agent-acp / pi-acp）都没触发过计划类工具，流量样本里也没有围栏代码块；这两项目前只由 mock 与构造用例覆盖。

## 测试

```sh
./t/run.sh        # headless 全链路（571 断言，零 token）

traffic 回放（M5-b）：`t/replay/` 里的真实流量样本（claude/pi 录制）经 `:AgentReplay <file>` 回放驱动全解析链——mock 夹具验证"契约被正确建模"，回放验证"契约本身没被误读"（两者互补）。录制指南见 `t/replay/README.md`。
# 真实 agent 冒烟（手动，耗 token）：
vim -Nu NONE -n -es -c 'let g:agent_shell_smoke = "claude"' -S t/smoke_real.vim -c 'qa!'
```

CI：GitHub Actions，Vim 9.1/9.2 矩阵（`.github/workflows/test.yml`）。

## Roadmap

**已交付**：M0 骨架 → M1 聊天 UI 基线 → M2 改动审查（vimdiff）→ M3 会话管理 → M4 生产力（补全/队列/成本/模式/图片）→ M5-a steering 中途转向 + M5-b traffic 回放 → **v0.2.0 真实试用驱动打磨**（流式拼接渲染 / 视图滚动跟随 / vim9 vimrc 兼容 / stderr 分级 / :AgentPick）→ **v0.3.0 轮次取消 + 上下文注入**（对拍 agentic.nvim 补齐的交互缺口：`<C-c>` 取消、文件/选区/诊断一键入上下文、待发附件可视管理）→ **v0.3.1 用户消息本地回显**（修复真实 agent 下自己发的消息不显示）→ **v0.4.0 切换会话修复**（pi 上切换生效、不再重播历史、多行消息不再掉进输入区）→ **v0.4.1 稳定性修复**（轮次进行中请求失败不再误清轮次状态；增删待发附件后流式输出与工具块不再写错行）→ **v0.5.0 多 Vim 并用**（会话登记表按工作目录隔离、互不覆盖；无参恢复取当前目录的最近会话）。→ **v0.6.0 轮次结束后自动切换**（`:AgentSessionLoad!`：忙时登记待切换，本轮及排队的消息跑完后自动切）。→ **v0.6.1 稳定性修复**（权限请求的答复在真实 agent 上从未工作：第一个请求被当成「无挂起」而卡死；回发的选项 id 是写死的。默认 `auto` 模式不触发，`:AgentMode default` 切到 Manual 后才用得到）。→ **v0.7.0 视觉分层**（整行语义着色：回答续行同色、思考行与工具行独立着色；日志三层；轮次分隔线；折叠标记隐藏；计划多行；围栏代码块缩进——见上面「视觉分层」一节。**计划多行与代码块缩进尚未在真实 agent 上验证**）。→ **v0.8.0 内置配色**（新增 `g:agent_shell_colors` 三档；**默认行为变更**：着色从跟随主题改为插件自带配色，重要层不再因主题撞色。升级后若觉配色与代码高亮不协调，`let g:agent_shell_colors = 'theme'` 回到旧行为）。→ **v0.8.1 配色可辨识度**（四个主角色两两可辨识：颜色距离 ≥ 40 写进 spec 并由测试把关；权限行加粗；用户消息青、工具行绿、权限红）。

**Backlog**（按用户反馈优先）：并行多会话——**选项 A 已做**（`:AgentSessionLoad!`：等本轮结束后自动切换，见上）；B（切走时后台轮次静默，丢输出、不推荐）与 C（真正按会话隔离轮次状态——busy、权限、队列、取消、转向全要按会话重构，是多 agent 重构）仍搁置。原三选项说明：后者需把 busy、权限、队列、取消、转向等全部按会话重构，是真正的多 agent 重构。真机实证：一轮进行中切到另一会话——claude 旧轮次继续跑完，pi 旧轮次被桥静默截断却报 `end_turn`；所以 C 只在 claude 上有意义，pi 上应保持「等轮次结束再切」；此前记的「切换不停轮次」描述有误：切换本就在同一进程内完成、不重启 agent，已随切换会话修复一并验证）、popup 预览（工具输出 / 参数的悬浮窗）、图片预览。详见 `research/competitive-analysis/`。

## 目录

```
plugin/agent-shell.vim        入口：命令与配置
autoload/agent_shell/         protocol / session / render / presets / diff / sessions / complete / replay 八模块
t/                            headless 测试 + mock 夹具 + 手动冒烟
research/                     调研资料（spike、竞品分析、roadmap）
openspec/                     spec 驱动开发的变更与规格
```

## License

[MIT](LICENSE)
