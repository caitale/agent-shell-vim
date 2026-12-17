# Tasks: palette-contrast

## 1. 实现

- [x] 1.1 `render.vim` 的 `ApplyBuiltinColors()` 色表：`You` → `['#8fbcbb', 109, '#1f7a80', 30]`、`TOOL` → `['#95b860', 107, '#5a7a30', 65]`、`PERM` → `['#eb6f92', 204, '#a04a2a', 130]`；`AI` 不动。`PERM` 的 `highlight` 命令追加 `cterm=bold gui=bold`——表结构不支持属性，单独一行 `execute`（在循环之后），深浅都加
- [x] 1.2 不动：三档分派 / `ResetHlGroups` / `OnColorScheme` / `ColorsMode` / syntax 规则 / 其余组色值

## 2. 测试（`t/test_visual.vim`）

**纪律**：色值从 `execute('silent! highlight X')` 的文本解析（`s:Guifg` / `s:Ctermfg` 已有）；**`l:` 前缀只在函数体内合法**。

- [x] 2.1 新增辅助函数 `s:Hsl(hex)` → `[h, s, l]`、`s:CtermRgb(idx)` → `#rrggbb`（16..231 立方 / ≥232 灰阶）、`s:ColorDist(a, b)` → 色相距离 + 明度距离 × 150（**公式与 spec 场景「内置配色的可辨识度」逐字一致**）
- [x] 2.2 新增**四条**断言 `colors_palette_contrast_dark_gui` / `_dark_cterm` / `_light_gui` / `_light_cterm`：每条对该维度下四主色（`You` / `TOOL` / `PERM` / `AI`）的六对算颜色距离，全部 ≥ 40。失败时把**该维度**最差一对的名字与距离拼进断言名（四个维度的最差对不同——一条 Check 拼不下）
  - 替换 `colors_builtin_distinct_dark` / `colors_builtin_distinct_light`（「两两不等」被距离 ≥ 40 蕴含，删除）
- [x] 2.3 `colors_important_distinct` 改为：`ERR` / `PERM` / `SESS` 三者的**呈现**互异——比较「guifg + 是否 bold」的复合键（`PERM` 与 `ERR` 同色但只有 `PERM` 粗）
- [x] 2.4 新增 **`colors_perm_bold_dark`** / **`colors_perm_bold_light`**（各一条）：`AgentShellPERM` 的 `highlight` 文本含 `cterm=bold` 且含 `gui=bold`；`AgentShellERR` 的不含 `bold`。**在 `'builtin'` 档下断**——`'theme'` 档下 `PERM` 是 `links to WarningMsg` 无 bold，且若主题给 `ErrorMsg` 设了 bold 会误红（现有顺序已是 builtin，别挪）
- [x] 2.5 `colors_light_scheme_values` 更新为 `s:Ctermfg('AgentShellYou') ==# '30' && s:Ctermfg('AgentShellTOOL') ==# '65'`（浅色 `You` 仍是 30，`TOOL` 从 29 变 65）
- [x] 2.6 全量 **571/0、TEST OK**（567 + 4）；`test_visual` 71 行（69 条 Check，2 条在 for 里各跑 2 次）。对账：`test_visual.vim` 的 `call s:Check` 数 == 结果行数（67 − 2 + 4 + 2 = **71**）

## 3. 文档

- [x] 3.1 README「视觉分层」一节的「颜色的来源」：`'builtin'` 条补「四个主角色（青 / 绿 / 红 / 中性）两两可辨识，有测试把关」，并明说**用户消息色与工具行色相对 v0.8.0 互换**（青给了用户、绿给了工具）
- [x] 3.2 README Roadmap：`v0.8.1 配色可辨识度`（patch）

## 4. 验证

- [x] 4.1 突变 **5/5 如预期**（真实实现上逐个套上）：① 红 `dark_gui You-TOOL=0.0` + `dark_cterm 11.8`；② 红 `dark_gui PERM-AI=20.2`；③ 红 `perm_bold_dark/light` + `important_distinct`；⑤ 红 `light_gui 13.4` + `light_cterm 17.8` + `light_scheme_values`；④ 阈值改 0 后四条 `palette_contrast` **全部不再红**（唯一还红的 `light_scheme_values` 是驱动脚本同时套了色号突变，与阈值无关）。原计划：
  - ① `TOOL` 深色改回 `#8fbcbb` → `colors_palette_contrast_dark_gui` 红（新色表的 `You` 就是 `#8fbcbb`——距离 0）；`ctermfg` 也改回 73 才红 `_dark_cterm`（距离 11.8）
  - ② `PERM` 深色改回 `#f6c177` → `colors_palette_contrast_dark_gui` 红（PERM–AI 距离 20）
  - ③ `PERM` 去掉 bold → `colors_perm_bold_dark` / `_light` 红，**`colors_important_distinct` 也红**（2.3 复合键的直接效果——是期望行为，不是 bug）
  - ⑤ 浅色 `TOOL` 改回 `#1f7a6e` → `colors_palette_contrast_light_gui` 红（新 `You #1f7a80` vs `#1f7a6e` 距离 13.4）
  - ④ 把测试里的阈值 40 改成 0 → ①②⑤ **全部不再红**（确认阈值在起作用，不是别的东西把它们弄红的）
- [x] 4.2 起因实证（`-u ~/.vimrc`，Rosé Pine Moon，tgc=1）：mock 会话逐行读 `synID`——`[你]` `#8fbcbb` 青、`▸ TOOL` `#95b860` 绿、`[PERM]` `#eb6f92` 红 **bold**、`[AI]` `#e0d6c3`。`[PERM]` / `[ERR]` 相邻序列在本探针里没复现（`AgentStop` 已清挂起状态，`PermAnswer` 走「无挂起」分支）——该路径由扫地僧用 Dispatch 复现、design D2 记录；「PERM 粗 / ERR 不粗」由 `colors_perm_bold_*` 钉住。原要求：用用户的真实配置（`vim -u ~/.vimrc -n -es --not-a-term`）跑 mock 会话，逐行读 `synID` 的实际色——`[你]` 青、`▸ TOOL` 绿、`[PERM]` 红 + bold（`synIDattr(…, 'bold')` 为 `'1'`）、`[ERR]` 红**不粗**、`[AI]` 米白；深色四主色六对距离全部 ≥ 40。**用户 vimrc 下 `tgc=1`，只验真彩一路**——256 色由 2.2 的 `_cterm` 两条（文本解析）覆盖。**`synIDattr(…, 'bold')` 只在 tgc 开时可读**（`-Nu NONE -es` 下读空串）——CI 形态的断言一律解析 `highlight` 文本另跑一段「agent 断开后按 `y` 答权限」的序列，确认 `[PERM]` / `[ERR]` 相邻时粗细区分看得见

## 5. 收尾

- [x] 5.1 评审两轮收敛：首轮 1 Major（spec「重要层」vs「权限」自相矛盾）/ 7 Minor（含我对 bold 行为的错误「实测」——bold 只在 clear / :colorscheme 时消失）→ 修订；二审 0 Major / 7 Minor（数字精度、适用范围——按 spec 文字独立实现距离计算，三方一致 77.7 / 46.2 / 42.5 / 49.9）。全部核实后落位
- [x] 5.2 verify 三维（Completeness 15/12 余 3 为收尾；Correctness **11/11** 场景有代码证据 + 具名通过断言、真源既有 9 场景零丢失；Coherence **13/13** design 契约对上代码）→ archive → chat-ui 真源 14 req、57→58 sc，全局 51 / 215；13 个未触及块逐字节不变
- [x] 5.3 已合并（PR #3，merge commit `c1dc1e0`；CI Vim 9.1 + 9.2 双绿）。提交 → PR → CI 双绿 → 合并 → **v0.8.1**（patch；发版前每个事实先核，README 第 309 行断言数 567 → **571**）
