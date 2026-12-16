# Tasks

## 1. 实现：配色分派

- [x] 1.1 `render.vim` 新增 `def ResetHlGroups()`：对本插件全部高亮组（级别表 17 个 + You / TOOL / Sep / TurnSep / AI / Think / Code / Fold）每组执行 `highlight clear X` + `highlight X ctermfg=NONE guifg=NONE ctermbg=NONE guibg=NONE`（**连底色一起压**——升级用户的 `AgentShellCode` 带底色，只压前景会残留）。**两步各管一半**（design D1）：单用 `clear` 对粘性组（v0.7.0 升级用户的全部组）无条件还原成旧的 default link、不是 cleared（`t/probe_sticky.vim` ⑧）；单用 `NONE` 对粘性 + 带底色的 direct 残留底色（四审实测）；`highlight X NONE` 单用对粘性组无效。不加 `highlight link X NONE`
- [x] 1.2 新增 `export def ApplyBuiltinColors()`：按 `&background` 分深 / 浅两套，用 `highlight X guifg=… ctermfg=…`（**direct、不带 `default`**）定义全部组。色值照 design D2 的表（浅色 `TOOL` 的 `ctermfg` 是 **29**，与 `You` 的 30 不同）；`Code` 组另带 `ctermbg` / `guibg`
- [x] 1.3 现有的 `highlight default link …` 那一段抽成 `ApplyThemeColors()`，**去掉 `default`**（`highlight link X <通用组>`）。注意：非 default link 在 `:colorscheme` 后会被 cleared（design D3 B1）——所以 1.6 的 `OnColorScheme` 对 theme 档也要重做
- [x] 1.4 `SetupHighlight()` 在 syntax 规则定义完之后：`ResetHlGroups()` → 按 `ColorsMode()` 分派：`'builtin'` → `ApplyBuiltinColors()`；`'theme'` → `ApplyThemeColors()`；`'none'` → 到此为止。`g:agent_shell_highlight = 0` 的早返回不动（在前，优先级更高；它**不清高亮组**——组无 syntax 引用，无害）
- [x] 1.5 新增 `def ColorsMode(): string`：`get(g:, 'agent_shell_colors', 'builtin')`；**先判 `type() == v:t_string`** 再 `index(['builtin','theme','none'], v)`；否则 `WarnInvalid(v)` + 返回 `'builtin'`。非字符串必须不报错——vim9 下对 Number / Float / List / Dict 做 `!=#` 抛 E1030（Using a String as a Number）。`WarnInvalid` 用 `Log('UI', …)`，以 `string(v)` 为键**每个非法值提示一次**
- [x] 1.6 `plugin/agent-shell.vim` 注册 `autocmd ColorScheme * call agent_shell#render#OnColorScheme()`；`render.vim` 新增 `export def OnColorScheme()`：**先判 `g:agent_shell_highlight = 0` 时 return**（与 `SetupHighlight` 对齐——否则着色关闭时 `:colorscheme` 仍会提示非法值）；`len(win_findbuf(bufnr(BUFNAME))) == 0` 时 return（**用 `win_findbuf` 不用 `bufwinnr`**——后者只看当前标签页）；否则**三档都重做**：`builtin` → `ApplyBuiltinColors()`；`theme` → `ApplyThemeColors()`；`none` → `ResetHlGroups()`（此时组可能是粘性露头的 default link，必须两步）。**`:colorscheme` 之后重做不必先 Reset**——此时组要么 cleared、要么 default link，`link` / `direct` 都直接生效

## 2. 测试

- [x] 2.1 `t/test_visual.vim` 追加。**取色值辅助**：解析 `execute('silent! highlight X')` 的文本——正则 `guifg=\(#\x\+\)`、`ctermfg=\(\d\+\)`、`links to \(\w\+\)`；先 `hlexists()` 判（语义断言：none 档「组存在但无色」）。**不要用 `synIDattr(…, 'fg#')`**——CI 环境（`-Nu NONE -es`，`t_Co` 空、`tgc` 关）读到空串，只有 `set termguicolors` 后才可读（design D5）。E411 在 `win_execute` 里不中止脚本，但仍用 `silent!` + `hlexists`。
  **两条隔离纪律（三审 Major 1 / 2）**：
  - **会留下粘性位的用例用专用组**——`highlight default link` 一旦执行，那个组的粘性位**永久**存在，之后所有读它的断言都会被污染（`:colorscheme` 后它还原成 default link，恰好等于某些断言的期望值，让突变抓不到）。预埋只用 `AgentShellCode`（带底色，同时覆盖两种残留），断言也只读它；其余用例一律读 `AgentShellAI` / `AgentShellPERM` / `AgentShellYou` / `AgentShellTOOL`
  - **涉及 `:colorscheme` 的用例按同背景比较**——`-Nu NONE` 下 `colorscheme default` 把 `&background` 设回 `light`（实测），`OnColorScheme` 会按新 bg 选浅色套；断言「相等」的对象必须是**同一 `&background` 下重新 `Open` 的值**，不能拿切之前的值
  - 断言列表（按此顺序；每组开头 `set background=` 复位）：
  - `colors_default_is_builtin`：未设、`dark` → `AgentShellAI` 文本含 `guifg=`、无 `links to`
  - `colors_builtin_distinct_dark`：`dark` + `Open` → `You` / `AI` / `TOOL` / `PERM` 的 `guifg` **两两不等**；`ctermfg` 同样
  - `colors_builtin_distinct_light`：`light` + `Open` → 同上（含 `You` ≠ `TOOL` 的 `ctermfg`：30 vs 29）
  - `colors_light_scheme_values`：`light` + `Open` → `AgentShellYou` 的 `ctermfg` 恰为 `30`、`AgentShellTOOL` 的恰为 `29`——**这条是突变 ⑥（`&background` 判断取反）唯一能抓到的地方**（取反只是深浅对调，「深浅不同」类断言不会红）
  - `colors_light_differs_from_dark`：深浅两套里 `AgentShellAI` 的 `guifg` 不同
  - `colors_important_distinct`：`ERR` / `PERM` / `SESS` 两两不等
  - `colors_theme_mode`：`'theme'` + `Open` → `AgentShellAI` 文本含 `links to String`
  - `colors_none_mode`：`'none'` + `Open` → `hlexists` 为真、文本为 `cleared` 且无 `links to` / `guifg`
  - `colors_none_keeps_conceal`：`'none'` 档下 `conceallevel` 仍为 2、`AgentShellFold` 仍含 `conceal`
  - `colors_switch_builtin_to_theme`：先 `builtin` `Open`，改 `'theme'` 再 `Open` → `links to String`（不残留 direct 色值）
  - `colors_switch_theme_to_none`：先 `'theme'`，改 `'none'` 再 `Open` → `cleared`、无 `links to`
  - `colors_switch_none_to_builtin`：先 `'none'`，改 `'builtin'` 再 `Open` → 含 `guifg=`
  - `colors_survive_colorscheme`：`dark`、`builtin` `Open` → `colorscheme default`（bg 变 light）→ 读 `guifg` → **`light` 下重新 `Open` 再读** → 两者相等；且不等于 `dark` 套的值
  - `colors_none_survives_colorscheme`：`'none'` `Open` → `colorscheme default` → 仍 `cleared`、无 `links to`（读的是 fresh 组——CI 里没有粘性位，突变 ②b 不会让它红）
  - `colors_theme_follows_colorscheme`：`'theme'` `Open` → **先断言 `AgentShellAI` 无粘性**（此刻它应是 `links to String` 且从未被 `default link` 过——即本用例排在预埋用例之前）→ `colorscheme evening` → 仍 `links to String`（不重做就是 cleared——B1）。用 `evening` / `blue`，不用 `desert`——`-Nu NONE` 下 desert.vim 不定义 `String`
  - `colors_survive_in_other_tab`：`dark`、`builtin` `Open` → `tabnew` → 在新 tab 里 `colorscheme evening`（不改 bg）→ `tabnext` 回去 → `guifg` 与切之前相等 → **结尾 `tabonly!`**（别把 tab 2 留给后面的用例）
  - `colors_no_window_defers`：聊天窗未开（`g:agent_shell_highlight` 保持 1）→ `colorscheme default` 不报错 → `Open` 后 `AgentShellAI` 含 `guifg=`
  - `colors_invalid_string`：`'rainbow'` + `Open` → `guifg` 与 builtin 相同；buffer 里有含「无效」的 `[UI]` 行
  - `colors_invalid_number`：`g:agent_shell_colors = 0` + `Open` → 不报错、`guifg` 与 builtin 相同
  - `colors_invalid_hinted_once`：同一非法值再 `Open` 一次 → 含「无效」的行数不变
  - `colors_highlight_off_wins`：`'builtin'` + `g:agent_shell_highlight = 0` + `Open` → 组无 syntax 定义（与现有 `visual_highlight_off_no_syntax` 互为对照）
  - **`colors_switch_to_none_after_upgrade`**（覆盖升级路径；**放在文件最后**）：预埋 `highlight default link AgentShellCode Comment`（模拟 v0.7.0 遗留的粘性位；用 `AgentShellCode` 是因为它**带底色**——同时覆盖「粘性」与「带底色」两种残留）→ `builtin` `Open` → 改 `'none'` `Open` → **读 `AgentShellCode`**：`cleared`、无 `links to`、**无 `ctermbg=` / `guibg=`**。这条是突变 ②b / ②c 唯一能变红的地方——CI 里其它的组都是 fresh 的。用专用组是为了不污染前面读 `AgentShellAI` 的用例
- [x] 2.2 既有断言不受影响：`visual_every_level_colored` / `visual_every_level_own_group` 在 `builtin` 档下仍成立（组名不变）。实现后跑全量核对
- [x] 2.3 `test_visual.vim` 已在 `t/run.sh`，无需改动；确认新断言进了汇总

## 3. 文档

- [x] 3.1（配置项三处对上：README 表 16 = autoload+plugin 变量 16 = 头部注释 16）README：配置表加 `g:agent_shell_colors` 一行（默认 `'builtin'`，三档）；「视觉分层」一节「颜色由 colorscheme 决定」改为三档说明 + 「内置配色不保证与代码高亮协调，想跟随主题设 `'theme'`」；**`plugin/agent-shell.vim` 头部注释的配置清单同步**——现有 **14 条**（缺 `g:agent_shell_replay_timeout`，既有偏差）：加 `g:agent_shell_colors`，顺手把 `replay_timeout` 补上 → 16 条
- [x] 3.2 Roadmap 加 v0.8.0 条目：**显式写明回退方式** `let g:agent_shell_colors = 'theme'`

## 4. 验证

- [x] 4.1 全量 `./t/run.sh`：**567/0、TEST OK**（基线 544 + 新增 23）。对账：`test_visual` 源码 67 条 Check == 结果 67 行。四个相关文件均 0 FAIL
- [x] 4.2 突变验证（副本的 `t/` 目录）：
  - ① 删掉 `ApplyBuiltinColors()` 调用 → `colors_default_is_builtin` 红
  - ②a 删掉 `ResetHlGroups()` 整个 → `colors_switch_builtin_to_theme` 红；`colors_theme_mode` / `colors_none_mode` / `colors_switch_theme_to_none` / `colors_switch_to_none_after_upgrade` **也会红**——CI 里它们紧跟在 builtin 用例后面，起点是 direct，不 Reset 则 `link` 无效、`cleared` 不成立（四审实跑 5 条）。这不是隔离问题
  - ②b `ResetHlGroups()` 改成只 `clear` → **只有 `colors_switch_to_none_after_upgrade` 能红**（CI 里其它组是 fresh 的，`clear` 恰好够）——红在「无 `links to`」那半边。预埋的是 `AgentShellCode`、断言读的也是它——若红的是别的用例，说明隔离没做好
  - ③ 删掉 `autocmd ColorScheme` → `colors_survive_colorscheme` / `colors_theme_follows_colorscheme` / `colors_survive_in_other_tab` 红；**`colors_none_survives_colorscheme` 不红**（fresh 组 `:colorscheme` 后本就是 cleared——若它红了，说明读到了带粘性位的组）
  - ④ `OnColorScheme` 恢复 `'theme'` 档的早返回 → `colors_theme_follows_colorscheme` 红（前提：它读的 `AgentShellAI` 无粘性位——被预埋污染的话，`:colorscheme` 后还原成 `links to String`，恰好等于期望值，**不会红**）
  - ⑤ 浅色分支返回深色表 → `colors_light_differs_from_dark` 红
  - ⑥ `&background` 判断取反 → **`colors_light_differs_from_dark` 不红**（取反只是深浅对调，两套仍不同）；能抓到的是 `colors_light_scheme_values`（浅色下 `You.ctermfg` 应为 30、取反后成了深色套的 152）
  - ⑦ `ColorsMode` 去掉类型判断、改成 `v ==# 'builtin' || …` → **完整测试里不可观测**（实现期实测）：fresh 进程里 `Open` 抛 E1030（`0 ==# 'builtin'`），但在 `test_visual.vim` 跑到 `colors_invalid_number` 时**不抛**、67 行全绿——原因未明（窗口在、`v` 类型是 Number、同一个 `def`）。`colors_invalid_number` 保留 `try/catch` + 「`num_err ==# ''`」断言，覆盖的是 fresh 路径；如实记录
  - ⑧ `OnColorScheme` 把 `win_findbuf` 换回 `bufwinnr` → `colors_survive_in_other_tab` 红
  - ⑨ 浅色 `TOOL` 的 `ctermfg` 改回 30 → `colors_builtin_distinct_light` 红
  - ⑩（②c）`ResetHlGroups()` 去掉 `clear`、只留 `ctermfg=NONE guifg=NONE ctermbg=NONE guibg=NONE` → **不可观测**（实现期实测）：`NONE` 那步连底色一起压，对实测过的四种形态（含粘性 + 带底色 direct）单用已够。四审预期的「底色残留」是在「`NONE` 只压前景」的前提下——实现采用了连底色压的写法，前提不成立。`clear` 保留为对「组从未存在」形态的保险
- [x] 4.3 起因实证（`vim -u ~/.vimrc`，Rosé Pine Moon）：theme 档下 `AI = PERM = #f6c177`、`You = TOOL = #ea9a97`（撞色复现）；builtin 档下 `AI #e0d6c3` / `PERM #f6c177` / `You #9ccfd8` / `TOOL #8fbcbb`——PERM ≠ AI、TOOL ≠ You **成立**

## 5. 收尾

- [x] 5.1 评审四轮收敛：首轮 5 Major / 8 Minor → 二审 2 Blocker / 3 Major / 6 Minor → 三审 3 Major / 4 Minor → 四审 0 Major / 4 Minor（Ready for approval）。全部对照 Vim 实测核实后落位
- [x] 5.2 verify 三维（Completeness 17/14 余 3 为收尾；Correctness 15/15 场景有代码证据 + 具名通过断言、既有场景零丢失；Coherence design 17 条契约逐条对上代码）→ archive → chat-ui 真源 13→14 req、47→57 sc，全局 51/214
- [x] 5.3 已合并（PR #2，merge commit `e69dbfd`；CI Vim 9.1 + 9.2 双绿；探针 `probe_cs` / `probe_sticky` 随 change 入库）。提交（**`t/probe_cs.vim` 与 `t/probe_sticky.vim` 随 change 入库**——design D3 的实测依据；不进 `run.sh`）→ push → CI 绿（Vim 9.1 + 9.2）→ 合并。**发版与否另问**（minor，v0.8.0；说明须写明默认行为变更与 `'theme'` 回退方式）
