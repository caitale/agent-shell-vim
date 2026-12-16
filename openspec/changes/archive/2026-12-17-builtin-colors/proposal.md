# Proposal

## Why

v0.7.0 把聊天窗口的全部着色链接到 Vim 的通用高亮组、由 colorscheme 决定色值。分层是否成立因此取决于主题：在 Rosé Pine Moon 下 `WarningMsg`（权限请求）与 `String`（agent 回答）是同一个色值 `#f6c177`，`Special`（工具摘要行）与 `Identifier`（用户消息）同为 `#ea9a97`——**「重要层醒目」在这类主题下失效**：要用户按键的权限请求混在回答里，分不清。分层的本意是「重要的看得到、噪音可忽略」，这是一项功能而不是审美偏好，不该依赖主题碰巧给了什么颜色。

## What Changes

- 新增配置项 `g:agent_shell_colors`，三档：
  - `'builtin'`（**默认**）：插件自带一套配色。深色 / 浅色背景各一套，为每个语义层指定互不相同的颜色，保证重要层与回答、用户消息、工具行在两套下都可区分。
  - `'theme'`：链接到 Vim 通用高亮组、由 colorscheme 决定色值（即 v0.7.0 的行为）。
  - `'none'`：不定义任何颜色，全部默认色。
- `g:agent_shell_highlight = 0` 的语义不变（整体关闭着色与折叠标记隐藏），优先级高于 `g:agent_shell_colors`。
- 用户执行 `:colorscheme` 之后三档都重新应用：`:colorscheme` 对高亮组是破坏性的（直接色值被清、非 default 的链接被清、带 default 链接历史的组被还原成旧链接），不重做就会丢色或露头成旧色。
- 自带配色的可辨识性由测试保证：在默认配色下，重要层、回答、用户消息、工具行两两不同色；深色与浅色背景各验一遍。
- **BREAKING**（轻微）：默认行为从「跟随主题」变为「内置配色」。升级后观感会变；想保留 v0.7.0 的行为需显式 `let g:agent_shell_colors = 'theme'`。按 Semver 这是「行为变更的 minor」而非 major：没有移除任何接口，旧行为一行配置即可恢复；README Roadmap 条目会显式写明回退方式。
- 切换档位、以及 `:colorscheme` 之后，各档位都按新设置生效、不残留——v0.7.0 的高亮组带「粘性 default link」，`:colorscheme` 会把它们还原成旧链接；而新的「跟随主题」链接不带 default，`:colorscheme` 会把它清空。三档都要在 `ColorScheme` 事件上重新应用（design D3）。

## Capabilities

### New Capabilities

（无）

### Modified Capabilities

- `chat-ui`：「语义着色」requirement 的最后一句（「颜色全部链接到 Vim 的语义高亮组，具体色值由用户的 colorscheme 决定」）改为可配置的三档来源，默认内置配色；补入 `g:agent_shell_highlight = 0` 整体关闭的既有行为（此前只在 README 里，真源没有 requirement）；新增「内置配色下各层可区分」与「切换 colorscheme 后内置配色仍在」两个场景。

## Impact

- **代码**：`autoload/agent_shell/render.vim` 的 `SetupHighlight()`——`highlight default link` 那一段改为 `ResetHlGroups()` + 按 `g:agent_shell_colors` 分派；新增内置配色 / 跟随主题两个函数；监听 `ColorScheme` 事件重新应用。syntax 规则本身不变。`plugin/agent-shell.vim` 注册 `ColorScheme` 自动命令并同步头部注释的配置清单。
- **配置**：新增 `g:agent_shell_colors`（配置项 15 → 16）。README 配置表、「视觉分层」一节需同步。
- **发版**：新增配置项 + 默认行为变更 → minor（v0.8.0）。
- **兼容**：`cterm` / `gui` 两套都定义；256 色与真彩色终端均可读。只支持 Vim 9.x 的既定方针不变。
- **不受影响**：buffer 文本、`[标签]`、命令、键位、折叠机制、其余 requirement。
