# UI/UX 调研：Vim 生态的 UI 框架与优秀交互样本

> 2026-12-13。功能趋于完整（v0.6.0，457 断言）之后，下一步是「用起来顺不顺」。
> 本文回答三个问题：①Vim 生态有哪些现成的 UI 组件；②哪些插件的交互做得好、好在哪；
> ③对 agent-shell-vim 这个「聊天窗口」来说，哪些能借。
>
> 方法：联网搜（WebSearch / WebFetch 读 README 与 MANUAL 原文）+ 读本机已装插件的源码。
> 文中的 API 签名与按键表均引自各项目的官方文档；没写到的地方标注「文档未说明」。

## 0. 我们的约束（先划边界）

- **狭义 Vim 9.x，不做 Neovim 兼容**（方言决策，2026-11-10 定）。所以 Neovim 那套
  （`nvim_open_win` / extmarks / `nui.nvim` / `snacks.nvim` / `render-markdown.nvim`）**用不了**。
- 本机 Vim 9.2 Huge：`+popupwin +textprop +terminal +conceal +timers`——Vim 端能用的 UI 原语都有。
- Vim **没有** extmarks（不能把标记「钉」在文本位置上，滚动后会漂）、没有现成的 markdown 渲染器。
- Vim **有** popup window（`popup_create`，8.1.1564+）、text properties、`conceal`、sign column、statusline 表达式、
  `complete()` 原生补全菜单。**headless 下也能建 popup**（实测 `popup_create` 返回 1001）——所以 popup 类 UI 可以进自动化测试。

## 1. UI 组件库

### 1.1 vim-quickui（skywind3000）——Vim 端唯一的「UI 框架」

- https://github.com/skywind3000/vim-quickui · 1.2k★ · MIT · **2026-06 仍在维护** · 纯 VimScript **零依赖**
- 支持 Vim 8.2+ 与 Neovim 0.4+；键盘 `hjkl` + Enter + Esc，**完整鼠标支持**；多套配色（Borland / gruvbox / solarized）与边框样式
- 定位原文：「Borland/Turbo C++ inspired TUI widget library」——数据驱动，声明控件、拿回字典

| 控件 | 函数 | 用途 | 与本项目的相关度 |
|---|---|---|---|
| **Listbox** | `quickui#listbox#open(content, opts)` | 可滚动列表，`/` `?` 搜索，滚轮，千条不卡 | **高**——会话选择 |
| **Preview** | `quickui#preview#open(filename_or_list, opts)` | 光标旁预览窗，移开光标自动关 | **高**——工具输出 / 参数预览（popup 预览） |
| **Textbox** | `quickui#textbox#open(textlist, opts)` | 任意文本的弹窗，带语法高亮，HJKL 滚动 | **高**——看长消息 / diff |
| **Inputbox** | `quickui#input#open(prompt [, text [, history_key]])` | 单行输入弹窗，`input()` 的替代 | 中——`,aS` 发一句 |
| **Confirm** | `quickui#confirm#open(msg, [choices, [default, [title]]])` | 简单选择，`h` `l` 切、空格确认 | 中——权限确认 |
| **Dialog** | `quickui#dialog#open(items, opts)` | 7 种控件（label/input/radio/check/button/separator/dropdown）声明式表单，返回字典 | 低——配置面板 |
| Context menu / Menubar | `quickui#context#open(content, opts)` | 右键式菜单 / 顶部菜单栏 | 中——工具块上的操作菜单 |
| Terminal | `quickui#terminal#open(cmd, opts)` | popup 里跑终端 | 低 |

**Listbox 的 API 细节**（`MANUAL.md`）：`content` 是 `[text, command]` 列表；`opts` 有 `title` / `index`（初始光标，0 起）/ `w` / `h` / `col` / `line` / `color` / `syntax` / `callback`。
`callback` 收到选中项的下标，Esc 退出是 `-1`。`g:quickui#listbox#cursor` 存上次的光标位置（可用来「恢复上次位置」）。
另有一个阻塞版 `quickui#listbox#inputlist(list, opts)`——**open 是非阻塞的（立即回到事件循环），inputlist 是阻塞的**。
按键：`j/k`、`J/K` 半页、`H/L` 整页、`g/G`、`/` `?` 搜索、`:` 跳行、`n/N` 下一个匹配；**并且每个键都有 Ctrl 版本**——原文：「hjkl or n may be overridden by user hotkeys, so CTRL+hjkl or CTRL+n can always be used」。

**Preview 的 API 细节**：`opts` 有 `cursor`（>0 时用 cursorline 高亮那一行）/ `number` / `syntax` / `title` / `persist`（默认 **`CursorMoved` 时自动关**，设 1 则手动关）/ `col` / `line` / `w` / `h`。`filename` 也可以是**字符串列表**（直接显示内容）。可 `quickui#preview#scroll(offset)`。

**Textbox 的 API 细节**：`open(textlist, opts)`，另有 `command(cmd, opts)` 直接跑 shell 命令把输出放进去。`opts.close = 'button'` 显示关闭按钮。

**对本项目的意义**：quickui 是「拿来即用」的——它是**独立插件**，用户装了就能被我们调用；但**不能让 agent-shell-vim 硬依赖它**（我们一直是零依赖）。可行的姿势是「有则用、无则降级」。

### 1.2 其他

| 项目 | 性质 | 说明 |
|---|---|---|
| **vim-clap**（liuchengxu，2.1k★） | 模糊查找器 | Vim/Neovim 双端。作者的设计原则原文：**「只要不是常驻窗口，都应该使用 popup 进行展示」**。`g:clap_layout` 的位置与大小**相对于唤出它的那个窗口**。性能靠 Rust 扩展 |
| **LeaderF**（Yggdroot，1.6k★） | 模糊查找器 | Python；有 popup 模式（Vim 8.1.1615+）。**本机已装**——它的帮助 / 信息弹窗用 `popup_create` |
| **fuzzbox.vim** | Vim 9 模糊查找器 | 「native popup UI, minimal dependencies」，只支持 Vim 9 |
| **vim-floaterm** | 浮动终端 | **本机已装**。双轨实现：Neovim 走 `nvim_open_win`，Vim 走 `popup_create` |
| **vim-choosewin** | 窗口选择 | 本机已装 |
| lightline / airline | 状态栏 | 本机已装 lightline。**我们的 busy 转圈 / ⏳ 标记画在 window-local statusline 上**——与它们共存（不改全局 statusline） |

### 1.3 Neovim 那边（**用不了，但值得看它们解决了什么问题**）

avante.nvim（17.9k★）的依赖清单本身就是一张「Neovim UI 生态地图」：

- `nui.nvim`（必需）——浮窗 / 布局 / 事件的基础设施
- `render-markdown.nvim`——markdown 渲染
- `snacks.nvim` / `dressing.nvim`（可选）——现代化的 `vim.ui.input` / `vim.ui.select`
- `nvim-treesitter`、`nvim-web-devicons` / `mini.icons`

**这张地图告诉我们 Vim 端缺什么**：没有 nui 的等价物（quickui 勉强算半套）、没有 markdown 渲染器、没有图标。
所以在 Vim 端做 UI，这些都要自己写，或者用 Vim 原语降级（`conceal` + syntax + 缩进）。

## 2. 交互做得好的插件——好在哪

### 2.1 最直接的对标：agentic.nvim（Neovim 的 ACP 客户端）

> 「AI 每次要改文件、跑命令之前……聊天窗口内立刻出现两样东西：**diff 预览**（split 并排 / inline 内联，`]c` / `[c` 在 hunk 间跳转）；
> **审批按钮**：绿底 = 允许类选项，红底 = 拒绝类选项；**按下数字键**提交决定，diff 预览随即清理，Agent 继续往下跑。」

可借鉴的具体手法：

1. **权限确认 + diff 预览同时出现**——用户在按 y/n 之前**就看得到要改什么**，不用先按 `d` 再回来按 `y`。
   我们现在：权限请求只有一行 `[PERM] Agent 请求权限 → y 允许 / n 拒绝`，要看 diff 得另按 `d`。
2. **数字键 + 颜色编码**：选项按序号编号，允许绿、拒绝红。眼扫一下就知道按哪个。
   我们现在：`y` → `allow_once`、`n` → `reject_once`（`render.vim:529-530` 硬编码）。核实过的事实：
   `PermAnswer(optionId)` 本身是通用的（接受任意 optionId），但**键位把 optionId 写死了**——
   agent 若发别的 id（ACP 还有 `allow_always` 之类），按 `y` 会答一个不存在的选项；
   也没有「总是允许」的入口。真机流量里 claude 的权限请求只有 2 个选项，所以**数字键的紧迫性不高**，
   但「按实际 options 渲染键位」是正确性修复。
3. **确认后自动清理预览**——不留残骸。
4. **`windows.stack`——侧边栏里堆叠多个面板**（chat / todos / code / files / diagnostics），顺序可配。Changed-files 面板：**一行一个 agent 改过的文件**。
5. **Follow toggle**（默认 `<localLeader>a`）：自动滚到底部，可关。
6. **Attention bell/badge**：聊天窗口不在焦点 / 没有窗口跟随时，用铃声或角标提醒。**「等待权限」发生在用户正在看代码的时候**——这个提醒很重要。
7. 会话可在 Neovim ↔ 终端之间搬（和我们今天验证的一样）。

### 2.2 avante.nvim 的两个配置项，是两种 UX 取舍的范本

- **`confirmation_ui_style: "popup" | "inline_buttons"`**——权限确认可以是「弹窗」也可以是「聊天流里的内联按钮」。前者打断、信息全；后者不打断、省空间。**做成可配**。
- **`acp_follow_agent_locations`**——agent 改文件时自动打开并跳到那一行。是「跟着看」还是「别烦我」的取舍。也做成可配。
- 输入区：`input = { prefix = "> ", height = 8 }`，**侧边栏里 `i` 聚焦输入**；`submit = { normal = "<CR>", insert = "<C-s>" }`。
- 推荐 `laststatus = 3`（全局状态栏）才能让视图「完全折叠」。
- Zen Mode：看起来像 CLI，底层是编辑器。

### 2.3 Vim 端的通用好手法（来自 quickui / clap / 本机插件）

| 手法 | 出处 | 好在哪 |
|---|---|---|
| **非常驻的东西用 popup** | vim-clap 作者的原则 | 不扰动窗口布局——vim-clap 的整个卖点 |
| **位置相对于唤出窗口** | vim-clap `g:clap_layout` | 从右侧竖窗唤出选择器时，它贴着那个窗口，而不是屏幕中央 |
| **每个键都有 Ctrl 版本** | quickui listbox | 用户的自定义映射可能盖掉 `j` `k` `n`——Ctrl 版永远可用 |
| **记住上次的光标位置** | quickui `g:quickui#listbox#cursor` | 再次打开时停在上次选的地方 |
| **预览窗移开光标自动关** | quickui preview 默认行为 | 看完就走，不用手动关；`persist` 可改成手动 |
| **预览窗里开 cursorline + 语法高亮** | quickui preview | 「peek 符号定义」时尤其有用 |
| **`conceal` 隐藏标记** | Vim 原语 | 折叠标记不碍眼——**我们已经在用**（`«as»`） |
| **sign column 做侧边标记** | vim-gitgutter | 改动标记在侧栏，不污染正文 |
| **window-local statusline** | Vim 原语 | 我们 busy 转圈的画法——零 buffer 残留 |
| **buffer 本地映射** | Vim 原语 | 聊天窗内的 `y` `n` `d` `<CR>`——只在那个窗口生效 |
| **阻塞 vs 非阻塞两个版本** | quickui `inputlist` vs `open` | 脚本里要立刻拿到结果用阻塞；不想卡事件循环用非阻塞 |

## 3. 对 agent-shell-vim 的落地建议（按投入产出排）

> 现状回顾：聊天窗是**普通 buffer + 分割窗口**；历史区纯文本，行首 `[你]` `[AI]` `[TOOL]` `[SESS]` 等前缀；
> 工具调用是折叠块；busy 画在 window-local statusline；输入区是 buffer 尾部的一段。

### 第一梯队（收益大、风险小）

| # | 改进 | 借自 | 做法 | 规模 |
|---|---|---|---|---|
| A | **权限确认与 diff 预览同时出现** | agentic.nvim | 权限请求到达时，若是 edit 类工具，自动在旁边开预览（vimdiff 或 popup）；答复后自动关 | 中 |
| B | **权限选项按 agent 实际发来的渲染** | agentic.nvim | `request_permission` 的 `options` 是列表——按实际 optionId 渲染键位（现在是写死的 `y`→`allow_once` / `n`→`reject_once`），多时用数字键，允许绿 / 拒绝红。**兼正确性修复**：agent 发别的 id 时 `y` 会答一个不存在的选项 | 小 |
| C | **会话选择改成可搜索列表** | quickui listbox | 现在是「`:AgentSessionList` 打印序号 → 记住 → `:AgentSessionLoad N`」两步；改成弹出列表、`j/k` 选、Enter 恢复。claude 有 40+ 条，**搜索是刚需** | 中 |
| D | **popup 预览工具输出 / 参数**（Backlog 里已有） | quickui preview / textbox | 渲染工具调用时按 id 留一份 `rawInput` / `rawOutput`（设上限）；光标停在工具行按 `K` 或自动弹出 | 中 |
| E | **「需要你答复」的提醒** | agentic.nvim attention bell | 用户在看代码、agent 在等权限时——状态栏高亮 + 可选 `bell` | 小 |

### 第二梯队（打磨）

| # | 改进 | 借自 | 说明 |
|---|---|---|---|
| F | **待切换 / 排队 / 权限的统一状态区** | avante `windows.stack` | 现在这些信息散在各行日志里；侧边栏底部或顶部固定一块显示「⏳ 待切换 · 排队 2 · 等待权限」 |
| G | **changed-files 面板** | agentic.nvim `<localLeader>f` | 一行一个本会话 agent 改过的文件——我们已有 diff 队列，差一个总览 |
| H | **follow 开关 + 上翻即暂停的明确提示** | agentic follow toggle | 我们已有「上翻暂停跟随」，缺一个可见的「已暂停，按 G 恢复」提示 |
| I | **工具块的上下文菜单** | quickui context menu | 工具行上按某键：查看输出 / 重做 / 复制命令 |
| J | **`,aS` 的单行输入改成弹窗** | quickui inputbox | 现在是命令行；弹窗有历史、能编辑 |

### 明智不做的（与之前的结论一致）

- markdown 渲染：Neovim 那边靠 tree-sitter + render-markdown；Vim 没有等价物，自写是「最大隐形工作量」。维持纯文本 + 代码块缩进。
- 图片预览：TUI 无画像素能力，只能靠 Kitty Graphics Protocol，滚动会错位。
- Neovim 兼容 / extmarks：方言决策已定，勿重复调研。

### 依赖策略

- **不硬依赖 quickui**——我们一直是零依赖，这是卖点。
- 可行的姿势：①**借它的设计，用 Vim 原语自己实现**（popup window 直接调，代码量不大）；②或「检测到 quickui 则用它，否则降级到现有的序号列表」。
- 倾向 ①：C / D 两个功能用 `popup_create` + `popup_filter` 手写并不复杂，而且**headless 可测**；引入对另一个插件的运行时检测会增加维护面。

## 4. 待验证 / 开放问题

- `popup_filter` 的按键分发在 insert 与 normal 模式下的行为（Vim 的 popup 里没有「模式」概念，全靠 filter 函数收 key）——做 C 之前要实测。
- popup 的**位置相对于唤出窗口**（clap 的做法）用 `popup_atcursor()` / `popup_locate()` 怎么表达——未实测。
- 权限请求到达时**自动开 diff 预览**对现有 vimdiff 审查流（`diff.Review()`）的改动面——未评估。
- quickui 在 headless 下的可测性（它内部也是 `popup_create`，理论上可以）——未实测。
- 用户当前终端是 `xterm-256color`、未设 `COLORTERM`：**真彩色不可用**，颜色只能用到 256 色 palette——「允许绿 / 拒绝红」要选 256 色里对比度够的色号。
