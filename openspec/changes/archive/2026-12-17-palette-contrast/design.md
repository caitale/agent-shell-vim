# Design: palette-contrast — 内置配色的可辨识度

## D1. 把「两两不同色」升级为可计算的「两两可辨识」

**决策**：spec 约束改为颜色距离 ≥ 40，距离 = 色相距离（度，HSL）+ 明度距离 × 150。真彩与 256 色两种模式都算，深 / 浅两套都要过。

**为什么是这个公式**：
- 只看色相不够：两个颜色可以色相相同但一深一浅（粉红 vs 灰）——明度差能区分它们。
- 只看「色相 或 明度」也不够：实测 `PERM #ff5f87`（256 色）vs `AI #e4e4e4`——色相差 15°、明度差 0.21，按「色相 ≥ 40° **或** 明度 ≥ 0.25」判失败，但肉眼里亮粉红与浅灰清晰可辨（饱和度差异体现为明度差）。组合距离 = 15 + 0.21 × 150 = 46.5 ✓。
- 明度系数 150 的经验依据：明度差 0.1 大约相当于色相差 15°。阈值 40 ≈ 「色相差 40°」或「明度差 0.27」或两者的线性组合。

**对照（同一规则下的最差一对）**：

| | 深色·真彩 | 深色·256色 | 浅色·真彩 | 浅色·256色 |
|---|---|---|---|---|
| v0.8.0 | 20 ✗（PERM–AI） | 35 ✗（You–TOOL） | 15 ✗（You–TOOL） | 18 ✗（You–TOOL） |
| 本 change | 78 | 46 | 42 | 50 |

v0.8.0 失败的正是用户实测报的两对。

## D2. 新色表（四主色）

| 角色 | 深色（gui / cterm） | 浅色（gui / cterm） | 色相 |
|---|---|---|---|
| `You` 用户消息 | `#8fbcbb` / 109 | `#1f7a80` / 30 | 青 ~180° |
| `TOOL` 工具摘要行 | `#95b860` / 107 | `#5a7a30` / 65 | 绿 ~85° |
| `PERM` 权限（**加粗**） | `#eb6f92` / 204 | `#a04a2a` / 130 | 红 ~343° / 16° |
| `AI` 回答（不变） | `#e0d6c3` / 254 | `#3f3830` / 237 | 中性 |

其余组不动（`ERR` / `DIFF` / `SESS` / `PLAN` / `Think` / `Fold` / `Sep` / `TurnSep` / `normal` / `noise` / `Code`）。

**怎么选出来的**（不是手挑）：带语义约束的穷举搜索——
- `AI`：中性、不抢眼 → 固定为 `text`（低饱和暖白 / 暖灰）
- `PERM`：警示暖色 → 红 / 橙 / 洋红色相区间，高饱和
- `You`：冷色 → 青 / 蓝绿 / 蓝区间
- `TOOL`：剩下的 → 绿 / 黄绿 / 紫 / 金区间（避开红橙，留给 `PERM`）
- 每个候选色先过对比度筛（真彩 ≥ 4.5:1、256 色 ≥ 3:1，在 Rosé Pine 的 `base` 底色上），再穷举四色组合、按最差一对的距离排序。

搜索里学到的两件事（写进 design 免得以后再踩）：
- **`TOOL` 不能用紫**：深色下紫（`#b4a0e8`，h=257°）与 `SESS`（`#c4a7e7`，h=267°）距离只有 12——数学上最优的组合在语义上撞了会话切换色。改用绿。
- **浅色下 `PERM` 只有砖红一个选择**：洋红 / 玫红在浅底上对比度全不过关（< 4.5）。

**有意接受的擦线对**（不是四主色，不在 spec 约束内，如实记录）：
- `PERM` vs `ERR`：深色下**同色**（都是 `#eb6f92`，距离 0）；浅色 15。两者**会在真实路径里连续相邻**——`session.vim` 的 `PermAnswer()`：`SendRaw` 失败先打 `[ERR] 发送失败`，紧接着打 `[PERM] 已答复`（agent 断开后用户按 `y` 答权限即复现）。这是本 change **有意**的选择（D3）：语义上都是「必须停下看」，靠 `PERM` 加粗 + `[PERM]` / `[ERR]` 标签区分。
- `PERM` vs `DIFF`：深 41（真彩）/ 38（256 色），浅 35。两者同属「等你处理」的重要层，各自带 `[PERM]` / `[DIFF]` 标签。
- `TOOL`（绿）vs `normal` 层（青绿 `#8ebaa6`，如 `[MODE]`）：真彩 83 / **256 色 42**——`:AgentMode` 切换后 `[MODE]` 紧跟 `▸ TOOL` 会相邻。256 色下擦线；工具行带 `▸ TOOL` 前缀。

## D3. 权限加粗

`PERM` 与 `ERR` 在深色下同为 `#eb6f92`——语义上都是「必须停下看」，同色可接受；**`PERM` 加 `cterm=bold gui=bold` 区分**（权限是唯一需要立刻动手的行，理应更醒目）。浅色下两者本就不同色（`#a04a2a` vs `#b3261e`），但同样加粗保持一致。**两个都写是必要的**：`tgc` 关时 Vim 用 `cterm=`、开时用 `gui=`——只写一个，在另一种终端模式下读不到粗体。

**bold 的真实行为**（评审一轮纠正后重测，`-Nu NONE -es`，Vim 9.1 / 9.2 一致）：

| 操作 | 结果 |
|---|---|
| 只重设颜色、不先 clear（`highlight X guifg=… ctermfg=…`） | **bold 保留** |
| 单步 `highlight X ctermfg=NONE guifg=NONE ctermbg=NONE guibg=NONE`（不 clear） | 颜色清了、**bold 仍在** |
| `ResetHlGroups` 的两步（`clear` + `NONE`） | `cleared`，bold 一并清掉 ✓ |
| `:colorscheme` | `cleared`（含属性）；随后 `highlight` 不写 bold 就没有 bold ✓ |

结论：**bold 只在「`clear` 或 `:colorscheme` 把组整个清掉」时才消失**——这是 `ResetHlGroups()` 的两步**不能简化成单步 NONE** 的第二个理由（第一个是粘性位，见 `builtin-colors` design D1）。两条路径都安全：切档走 `ResetHlGroups` 两步；`OnColorScheme` 在 `:colorscheme` 已 cleared 之后。**不要在循环之后用单独一行 `highlight AgentShellPERM … bold` 之后、再对它只改色不 clear**。

`highlight` 文本里 bold 的形态是 `cterm=bold` / `gui=bold`——测试用 `=~# '\%(gui\)\?=bold'` 断言。

## D4. 测试：可辨识度断言在运行时算，不写死色号

**决策**：新增 `s:ColorDist(a, b)`（解析 `highlight` 文本取 `guifg=` / `ctermfg=`，算 HSL 距离），**四个维度各一条断言** `colors_palette_contrast_dark_gui` / `_dark_cterm` / `_light_gui` / `_light_cterm`——每个维度断言四主色六对都 ≥ 40，失败时把该维度最差一对的名字与距离拼进断言名（四个维度的最差对不同，一条 Check 拼不下）。现有的 `colors_builtin_distinct_dark` / `_light`（「两两不等」）被它们蕴含，删除。

**实现要点**（全部 design 探针实证）：
- HSL 计算在 Vim legacy 函数里可行：`str2nr(hex[1:2], 16) / 255.0`、`max()`、`fmod()`、浮点除法在 `-Nu NONE -es` 下全部正常。
- 256 色编号 → rgb：`16..231` 是 `36r + 6g + b` 立方（刻度 `0/95/135/175/215/255`），`≥232` 是灰阶。
- **`l:` 前缀只在函数体内合法**——顶层的 `for [l:a, l:b]` 解构会让脚本静默中断（探针调试时踩的）。
- HSL 的负数归一（`h < 0` 时 `+360`）要在 **×60 之后**做——否则 `#eb6f92` 的色相算成 21585°。legacy 里 `1e9` 是 E15，写 `1.0e9`。
- 环形色相距离：`min(|ha − hb|, 360 − |ha − hb|)`；灰色（s = 0）色相取 0。
- 取色值解析 `execute('silent! highlight X')` 的文本，不用 `synIDattr`（CI 形态下读到空串）。

**与 spec 规则同构**：测试里 `s:ColorDist` 的公式必须与 spec 场景里写的逐字一致——这是「测试即规格」的落点。以后有人想改规则，spec 和测试要一起改。

## D5. 突变清单

| 突变 | 预期 |
|---|---|
| ① `TOOL` 深色改回 `#8fbcbb`（v0.8.0 的值） | `colors_palette_contrast_dark_gui` 红（新色表的 `You` 就是 `#8fbcbb`——真彩距离 **0**）；`ctermfg` 也改回 73 才红 `_dark_cterm`（109 vs 73 距离 11.8） |
| ② `PERM` 深色改回 `#f6c177`（金黄，与 `AI` 同色相） | `colors_palette_contrast_dark_gui` 红（PERM–AI 深色真彩距离 20） |
| ③ `PERM` 去掉 `cterm=bold gui=bold` | `colors_perm_bold_dark` / `_light` 红；`colors_important_distinct` 也红（复合键的直接效果，是期望行为） |
| ④ 测试里 `s:ColorDist` 的阈值 40 改成 0 | 不可观测——那是测试自己的突变，用来确认阈值在起作用：改成 0 后突变 ①② 都不再红 |
| ⑤ 浅色 `TOOL` 改回 `#1f7a6e`（v0.8.0 的值） | `colors_palette_contrast_light_gui` 红（新 `You #1f7a80` vs `#1f7a6e` 距离 13.4） |

## D6. 不改的东西

- 三档分派、`ResetHlGroups`、`OnColorScheme`、`ColorsMode`——一行不动。
- `'theme'` / `'none'` 档的行为。
- syntax 规则。
- `ERR` / `DIFF` / `SESS` 等其余组的色值。

## D7. 已知妥协

- **青（`You`）与绿（`TOOL`）在色相环上相邻**（~95°），在 256 色下距离 102 / 88——是六对里第二远的，不是擦线对，但不如红 / 青那样对比强烈。如果用户仍觉得分不清，下一步是把 `You` 换成蓝（`#7ba7d6`，搜索里 `sky` 的 dist 与 `PLAN` 蓝灰撞）——需要连 `PLAN` 一起调，不在本 change 范围。
- **色表取自 Rosé Pine 色板**——在其它背景色（如纯黑 `#000000` 或暖白 `#fdf6e3`）上的对比度未逐一验；`ApplyBuiltinColors` 的对比度筛只按 Rosé Pine 的 `base` 算。
- **阈值余量只有 2.5**：四维度里最紧的是浅色·真彩的 PERM–AI（42.5）。阈值 39–42 全绿、43 起红。以后改任何一个主角色的色号，先跑 `colors_palette_contrast_*`。
