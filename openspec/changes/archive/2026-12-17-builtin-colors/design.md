# Design

## D1：三档来源，分派在 `SetupHighlight()` 的最后一段；**切档先 clear 再建**

现状：`SetupHighlight()` 末尾是一串 `highlight default link AgentShellXXX <通用组>`。syntax 规则（match / region / contains）与颜色是分开的——**本 change 只动颜色这一段，syntax 规则一行不改**。

**高亮组的形态规则（实测，见 D3 的探针）**：一个组要么是 link 形态、要么是 direct 形态；对 direct 组用 `highlight link` **不生效**，`highlight default link` 对已有色值的组也是 no-op。所以切换档位必须先把旧形态打掉。

分派逻辑（vim9）：

```vim
var mode = ColorsMode()      # 'builtin' | 'theme' | 'none'；非法值 → builtin（D4）
ResetHlGroups()              # 每组：highlight clear X + highlight X ctermfg=NONE guifg=NONE
if mode ==# 'builtin'
  ApplyBuiltinColors()       # highlight X guifg=… ctermfg=…（direct，不带 default）
elseif mode ==# 'theme'
  ApplyThemeColors()         # highlight link X <通用组>（不带 default）
endif                        # 'none'：Reset 已把组打成无色，到此为止
```

- **`ResetHlGroups()` 是两步：`highlight clear X` + `highlight X ctermfg=NONE guifg=NONE`**（归因按三审 Minor 2 纠正）。实测（`t/probe_sticky.vim` ⑧，及三种形态的复核）：
  - **单用 `clear` 不够**——对粘性组（曾被 `highlight default link` 建过，v0.7.0 升级用户的全部组）它**无条件还原成那个 default link**，不是 cleared，与是否 `:colorscheme` 过无关
  - **`NONE` 那步要连底色一起压**：`highlight X ctermfg=NONE guifg=NONE ctermbg=NONE guibg=NONE`——只压前景时，**粘性 + 带底色的 direct**（升级用户的 `AgentShellCode` 就是）底色残留（四审 Minor 1，实测 `ctermbg=236` 留着）；连底色一起压后 fresh direct / 粘性 + direct / 粘性 + 带底色 direct / 粘性 + 已还原 link 四种形态都 cleared
  - **`clear` 不能省**：`highlight X NONE` 单用对粘性组无效（还原成 default link，不是 cleared）；`clear` 还负责把「组从未存在」的形态建出来。两步合起来覆盖全部实测形态
- **`'none'` 档就是 `ResetHlGroups()` 本身**——三档共用同一个起点，`OnColorScheme()` 里 `builtin` 与 `none` 都调它（D3）
- **不加 `highlight link X NONE`**：实测先 `clear` 再 `link NONE` 会让该组之后的 `highlight default link` 永久失效；本 change 不用 default，但别给后来者埋雷
- `g:agent_shell_highlight = 0` 的判断在更前面（`ClearOwnSyntax` 之后 `return`），**优先级天然高于本档**——不动。它**不清高亮组**：组没有 syntax 引用，视觉上无害（spec 的「关闭高亮」场景以「打开窗口」为 WHEN，成立）

## D2：内置配色的色值

**约束**：重要层 / 用户消息 / agent 回答 / 工具摘要行**两两不同色**（spec 场景的硬要求），`cterm` 与 `gui` 都定义，深色 / 浅色背景各一套。

| 组 | 语义 | 深色 `guifg` / `ctermfg` | 浅色 `guifg` / `ctermfg` |
|---|---|---|---|
| `AgentShellYou` | 用户消息 | `#9ccfd8` 青 / 152 | `#1f6f7a` / 30 |
| `AgentShellAI` | agent 回答 | `#e0d6c3` 暖白 / 254 | `#3f3830` / 237 |
| `AgentShellThink` | 思考 | `#908caa` 灰紫 / 103 | `#6f6690` / 60 |
| `AgentShellTOOL` | 工具摘要行 | `#8fbcbb` 青绿 / 73 | `#1f7a6e` / 29 |
| `AgentShellCode` | 围栏代码 | 回答色 + 底色 `#2a283e` / 236 | 回答色 + 底色 `#eae4d8` / 254 |
| `AgentShellFold` | 折叠标记 | `#524f67` / 240 | `#b0adbb` / 250 |
| `ERR` | 错误 | `#eb6f92` 玫红 / 204 | `#b3261e` / 124 |
| `PERM` | 权限请求 | `#f6c177` 金黄 / 215 | `#9a5b00` / 130 |
| `DIFF` | 改动待审查 | `#ebbcba` 粉 / 217 | `#8c3a52` / 131 |
| `SESS` | 会话切换 | `#c4a7e7` 淡紫 / 183 | `#6a3d9a` / 55 |
| `STEER` `QUEUE` `CTX` `IMG` `MODE` `RPLY` `CFG` `UI` | 普通层 | `#8ebaa6` 灰青 / 108 | `#3d6b5c` / 23 |
| `PLAN` | 计划 | `#7ba7d6` 蓝灰 / 110 | `#2a5fa8` / 25 |
| `ACP` `USE` `CMD` `LOG` | 噪音层 | `#6e6a86` 暗灰紫 / 244 | `#8a8896` / 248 |
| `TurnSep` `Sep` | 分隔线 | `#403e52` / 238 | `#c8c5d0` / 252 |

- **重要层用四种色**（红 / 金黄 / 粉 / 淡紫）：权限请求要你按键、错误要你看、改动待审查要你审、会话切换是操作结果——相邻两行若是同一色又分不开了
- **`PERM` 金黄、`TOOL` 青绿、`You` 青**——三者互不同色（spec 要求重要层与回答 / 用户 / 工具两两不同）。代价是 **`TOOL`（青绿）与 `You`（青）在深色下相近，而两者会直接相邻**——用户消息后 agent 的首个动作是工具调用时，`[你] …` 的下一行就是 `▸ TOOL …`（扫地僧 Major 5 实测；mock 里因为固定先推 plan 才有间隔）。接受：靠 `▸` 前缀区分；若用户反馈分不清，把 `TOOL` 换成暖色即可（改色号不算行为变更）
- **`PLAN` 不与 `You` 同色**：计划首行 `[PLAN] ✔` 紧跟在用户消息之后，两行相邻
- **色值的来源**：深色一套取自 Rosé Pine 色板（用户当前主题），浅色一套是同色相加深；**它们是默认值，不是规范**——spec 只约束「两两不同色」，不约束具体色号
- **`ctermfg` 用 256 色里稳定的编号**（避开 0–15）

## D3：`:colorscheme` 的真实行为——**粘性 default link**

**实测探针**：`t/probe_cs.vim`（初版，只测 fresh 组）+ `t/probe_sticky.vim`（本轮，测粘性）。Vim 的高亮组有一个隐藏的 **default 状态位**：

规则**按组的当前形态分**，不按「fresh / 粘性」分（二审 M1 的纠正；「曾被 default link」只影响 `clear` 与 `:colorscheme` 的结果）：

| 组的当前形态 | `:colorscheme` 之后 | `highlight clear X` 之后 | 直接 `highlight link X Y` |
|---|---|---|---|
| **default link**（粘性位） | 保持 | **还原成 default link** | 生效（换成 link Y） |
| direct（有色值） | 新建 → cleared；**曾被 default link → 还原成 default link** | 新建 → cleared；**曾被 default link → 还原成 default link** | **无效**（⑤）——必须先 Reset |
| 非 default link | **cleared**（二审 B1） | cleared | 生效 |
| cleared | cleared | cleared | 生效 |

**粘性位**：只要组曾被 `highlight default link` 建过就永久存在（`clear` 与 `highlight X NONE` 都清不掉，⑪）。v0.7.0 升级用户的全部组都带它；**新装用户没有**（本 change 不再用 default link）——CI 里永远是新装形态。

**结论**：
1. v0.7.0 用户的组全是粘性组。`:colorscheme` 会把它们还原成 v0.7.0 的通用组色值（在 Rosé Pine 下就是撞色的那套）——**每一档都会遇到**
2. **`OnColorScheme()` 对三档都要重做**——两轮各抓到一个错：初版只管 `builtin`（漏了 none 档露头成有色，⑯⑰）；上一轮加了「theme 档 link 自动跟随」的早返回（**B1**：非 default link 在 `:colorscheme` 后是 cleared，新装用户的 theme 档切主题就全无色——当时探针从 default link 起步，粘性位替它「还原」了，看起来像跟随）
3. **切档必须先 Reset**——对 direct 组 `link` 无效、对粘性组 `clear` 不是 cleared；只有 `ctermfg=NONE guifg=NONE` 能稳定打到 direct 无色。但 **`:colorscheme` 之后重做时不必 Reset**：此时组要么 cleared、要么 default link——对这两种形态 `link` / `direct` 都直接生效

**做法**：`plugin/agent-shell.vim` 注册 `autocmd ColorScheme * call agent_shell#render#OnColorScheme()`：

```vim
export def OnColorScheme()
  if exists('g:agent_shell_highlight') && !g:agent_shell_highlight
    return          # 与 SetupHighlight 对齐（四审 Minor 2）：着色整体关闭时不重做、也不提示非法值
  endif
  if len(win_findbuf(bufnr(BUFNAME))) == 0
    return          # 聊天窗没开（含在别的标签页的情况——bufwinnr 只看当前 tab，不能用）——下次 Open 会 SetupHighlight
  endif
  # 三档都重做（B1）：:colorscheme 对非 default link 也 cleared
  var mode = ColorsMode()
  if mode ==# 'builtin'
    ApplyBuiltinColors()
  elseif mode ==# 'theme'
    ApplyThemeColors()
  else
    ResetHlGroups()             # none：此时组可能是 default link（粘性露头）→ 必须两步 Reset
  endif
enddef
```

- **窗口判断用 `win_findbuf`**：`bufwinnr()` 只看当前标签页，聊天窗在另一个 tab 时返回 -1（实测）
- `ColorScheme` 事件在 colorscheme 执行完之后触发，`g:colors_name` 已就绪
- `builtin` 档重新 `ApplyBuiltinColors()` 时会按当时的 `&background` 选深 / 浅——切到浅色主题，内置配色自动换浅色套

## D4：非法取值——先判类型

vim9 里对 Number / Float / List / Dict 做 `!=# 'builtin'` 会抛 E1030（Using a String as a Number；`v !=# 'builtin'` 的形态下 Number 对 String 比较抛它）。实现期实测：`0 ==# 'builtin'` → E1030。注意三审报的 E1072 不对——那次是评审的探针没跑到这行。所以：

```vim
def ColorsMode(): string
  var v = get(g:, 'agent_shell_colors', 'builtin')
  if type(v) == v:t_string && index(['builtin', 'theme', 'none'], v) >= 0
    return v
  endif
  WarnInvalid(v)    # 每个非法值提示一次（记上次提示的值的字符串形式）
  return 'builtin'
enddef
```

- `g:agent_shell_colors = 0`（把开关当布尔用）是最常见的误用——必须不报错
- 提示用 `Log('UI', …)`；`SetupHighlight` 开头有 `win == -1` 的早返回，走到这里窗口一定在。粒度：**每个非法值一次**（先 `'rainbow'` 再 `'unicorn'` 提示两次），用 `string(v)` 作去重键

## D5：测试策略

- **取色值解析 `execute('silent! highlight X')` 的文本**（二审 B2）：`synIDattr(id, 'fg#')` 在 CI 环境（`-Nu NONE -es`，`t_Co` 为空、`termguicolors` 关）**读到空串**——只有 `set termguicolors` 之后才可读；我前几轮的探针都是在 `-u ~/.vimrc`（tgc 开）下跑的，换到 CI 就全读空。解析文本不依赖终端能力：正则 `guifg=\(#\x\+\)`、`ctermfg=\(\d\+\)`、`links to \(\w\+\)`，CI 与本地一致
- **未定义组**：`execute('silent! highlight <未定义>')` 抛 E411——在 `win_execute` 里**不会**中止脚本（错误被捕获进 buf 变量，二审 M2 实测；我上一轮写「静默中止」是错的，那次的真因是探针在脚本顶层用了 `l:` 前缀）。测试辅助仍先 `hlexists()` 判——这是**语义断言**（none 档「组存在但无色」），不是防崩
- **内置配色的「两两不同色」**：不测具体色号，测**关系**——四组的 `guifg` 两两不等；`ctermfg` 同样。深色 / 浅色各跑一遍（`set background=` 后重新 `Open`；`-Nu NONE` 下可直接切）
- **切档**：`builtin` → `theme`：`AgentShellAI` 变成 `links to String`；`theme` → `none`：文本为 `cleared` 且无 `links to`。两条都要——首轮扫地僧 Major 2 抓到的缺口
- **切 colorscheme**：`builtin` `Open` → 记 `guifg` → `colorscheme default` → 相等；`'none'` 档：切完仍 `cleared`；**`'theme'` 档：切完仍 `links to String`**（B1——不重做就是 cleared）
- **theme 档跟随的断言换主题**：`-Nu NONE` 下 `desert.vim` 不定义 `String`（`syntax` 没开）——用 `evening` 或 `blue`（它们把 `String` 链到 `Constant`，已验证）；或测试开头 `syntax enable`
- **突变**（全部在副本的 `t/` 跑）：
  - ① 删掉 `ApplyBuiltinColors()` 调用 → `colors_default_is_builtin` 红
  - ②a 删掉 `ResetHlGroups()` 整个 → `colors_switch_builtin_to_theme` 红（link 对 direct 组不生效，⑤）
  - ②b 把 `ResetHlGroups()` 改成只 `clear`（去掉 `ctermfg=NONE guifg=NONE`）→ **CI 里不可观测**：CI 的组是 fresh 的（本 change 不再用 default link），`clear` 恰好就是 cleared；`:colorscheme` 也不会凭空造出粘性位（二审 M1）。要让它可观测，测试得**手动预埋** `highlight default link AgentShellAI String` 模拟升级路径——`colors_switch_to_none_after_upgrade` 就是这么构造的；若构造不出，如实标注「仅覆盖升级路径」
  - ③ 删掉 `autocmd ColorScheme` → `colors_survive_colorscheme`、`colors_none_survives_colorscheme`、**`colors_theme_follows_colorscheme`** 都红
  - ④ `OnColorScheme` 恢复 `'theme'` 档的早返回（上一轮的错误写法）→ `colors_theme_follows_colorscheme` 红（B1：不重做就是 cleared）
  - ⑤ 浅色分支返回深色表 → `colors_light_differs_from_dark` 红
  - ⑥ `&background` 判断取反 → `colors_light_differs_from_dark` 红
  - ⑦ `ColorsMode` 去掉类型判断 → `colors_invalid_number` 红（报 E1030）
  - ⑧ `OnColorScheme` 把 `win_findbuf` 换回 `bufwinnr` → `colors_survive_in_other_tab` 红
  - ⑨ 浅色 `TOOL` 的 `ctermfg` 改回与 `You` 同号（30）→ `colors_builtin_distinct_light` 红
  - ⑩（②c）`ResetHlGroups()` 去掉 `clear`、只留 `ctermfg=NONE guifg=NONE` → `colors_switch_to_none_after_upgrade` 红（预埋组是带底色的 `AgentShellCode`，底色残留）；`clear` 单用（②b）→ 同一条也红（粘性组还原成 link）。两个突变靠同一条断言的两个半边抓：②b 抓「无 `links to`」、②c 抓「无 `ctermbg=`」

## D6：已知妥协

- **深色下 `You`（青）与 `TOOL`（青绿）明度相近**，且两者会直接相邻。靠 `▸` 前缀区分；不满意改色号
- **内置配色不保证与用户的代码高亮协调**——这是「不跟随主题」的固有代价，README 写明
- 256 色终端下 `ctermfg` 的实际显示取决于终端调色板，只能保证**编号**不同
- **粘性位无法清除**：每次 `:colorscheme` 都要重做一遍（`OnColorScheme`，三档）。这是 Vim 的行为，不是本 change 能绕开的。对 v0.7.0 升级用户它永远在；对新装用户它不存在——两条路径测试都要覆盖（新装 = CI 默认形态；升级 = 手动预埋 `highlight default link`）

## 风险与回滚

- **BREAKING（轻微）**：默认行为从跟随主题变为内置配色。回滚：`let g:agent_shell_colors = 'theme'`
- `autocmd ColorScheme` 在 `theme` 档早返回、无窗口时早返回，不影响其它插件
- 发版：新增配置项 + 默认行为变更 → **minor（v0.8.0）**
