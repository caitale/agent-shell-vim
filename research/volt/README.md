# volt — nvzone/volt 在狭义 Vim 上的可行性（调研）

**对标对象是 nvzone/volt**（1383 行 Lua）：一个响应式 UI 框架，状态 → 在普通 buffer 里画字符 UI。README 里 showcase 的 Menu / Minty / Typr 是用它做的上层插件。它与 nui.nvim 那条线分开调研，nui 部分见 `../uikit/`。

**整体路线决策**（弹窗 / buffer 渲染 / 树形表格 / 窗口布局各走哪条线）统一记在 `../README.md` 的「UI 路线决策」——volt 承担其中的 **buffer 渲染**和**控件**两块。

**结论：可行，但不能直译。** 渲染原语必须换，事件模型基本能同构实现。

| 探针 | 验证内容 | 结果 |
|---|---|---|
| `volt_route.vim` | 响应式渲染（buffer 画字） | 15/15 |
| `volt_events.vim` | 响应式事件（点击 / Tab 循环 / 鼠标列换算） | 16/16 |

---

## 一、volt 是什么

```
gen_data:  UI = 若干 section，每个声明自己的行数和起始行（row）
draw:      每 section 重绘 = 算每个片段的显示宽度 → 记进 clickables[row] → set_extmark(virt_text)
events:    <CR>/鼠标点 → 按 (row, col) 查 clickables 命中；<MouseMove> → hover；<Tab> 循环
```

**它依赖的 Neovim 专有能力极少**：`nvim_strwidth`、`nvim_set_hl`、`on_key`、extmark——**没有浮动窗口、没有 treesitter**。整个是在普通 buffer 里画字。这决定了它在 Vim 上比 nui 可行得多。

---

## 二、关键差异：virt_text 不能直译（实测）

volt 的渲染原语是 `virt_text`：buffer 铺满空行，UI 每行是**挂在行首的一串带高亮的片段**，不改 buffer 文本。Vim 的 textprop 有 `text` 字段（叫 "virtual text"），看着像，实测有四条硬差异：

| # | Vim textprop 虚拟文本 | 影响 |
|---|---|---|
| ① | **一行只能有一段**——同一行加第二个 text prop，第一个被顶掉 | volt 的「每行多片段各带高亮」直译失败 |
| ② | **`strdisplaywidth()` / `col('$')` 看不见它**（buffer 2 字节 + 虚拟文本 8 字节 → 宽度读 2） | 框架算不出列位置，只能自己记账 |
| ③ | **光标进不去**——`cursor(2,20)` 停在 buffer 文本末尾 | volt 的「光标列命中」模型失效 |
| ④ | 文档明说：鼠标点虚拟文本，光标落到行尾 | 同上 |

→ **结论：textprop 的虚拟文本只适合纯展示（仪表盘、图例、状态行），不适合按列交互的 UI。**

---

## 三、采用的渲染路线：真实文本 + textprop 只做高亮（`volt_route.vim`，15/15）

```vim
一行 = [{t: '  [x] ', hl: 'UikitSel', a: 'toggle-A'}, {t: 'Option A', hl: 'UikitOff'}, …]
  → setbufline 拼出真实文本（光标能落在任意列）
  → 每段一个 textprop（length 按字节）
  → clickables 按显示列记账
```

实证的行为：

- 5 个片段 → 5 条 textprop，各带各的高亮 ✓
- 光标落在 col 18 → 命中 `toggle-B` ✓（textprop 虚拟文本做不到）
- 局部重绘只改目标行，别的行的 prop 不受影响 ✓；重绘不累积 prop ✓
- **显示列 vs 字节**：命中表用显示列（`strdisplaywidth`），textprop 用字节（`length`）——`中文` 是显示列 4、字节 6。鼠标 / 光标给的是字节列，要换算（`ByteColToDisplay`）
- `nomodifiable` 下 `setbufline` 报 E21——UI 只读时框架要用 `setlocal modifiable` 包住重绘
- 性能：200 次整行重绘（setbufline + 5 prop）= **2ms**

---

## 四、事件模型（`volt_events.vim`，16/16）

| volt 的机制 | Vim 上的对应 | 结果 |
|---|---|---|
| 键盘点击（光标位置查表） | `getcurpos()` + `virtcol('.')` | ✓ |
| `<Tab>` / `<S-Tab>` 在可点击元素间循环 | 同构的 `CycleClickables()` | ✓ |
| 鼠标点击 | `<LeftMouse>` → `getmousepos()`（给 `line` / `column`，column 是字节列） | ✓（换算后命中） |
| **`<MouseMove>` 悬停** | **终端 Vim 没有**：`has('mousemove')=0`、`'mousemoveevent'` 选项不存在（E519）、映射触发 0 次。图形界面（gVim / MacVim）有 `'mousemoveevent'`（8.2.4674 起，文档写明 GUI 实现）——**未在无头环境验证** | ✗（终端）→ 用 `CursorMoved` 近似（键盘导航时等价；鼠标悬停无事件） |
| `vim.on_key` 全局按键钩子 | Vim 没有 → buffer 局部映射 + autocmd | 降级可用 |
| `nvim_get_hl` 取主题色派生 | `:highlight` 文本解析（`synIDattr` 在 tgc 关时读空） | ✓ |

### 在 Vim 上做不到的

- **鼠标悬停**（hover）：终端 Vim 没有移动事件（图形界面有，见上表）。volt 的 hover 交互（鼠标掠过高亮）在终端里只能靠光标移动触发。**本项目已决定先不考虑太多鼠标操作**，这一项不构成阻碍。
- **`prop_remove()` 只作用于当前 buffer**（`prop_add` / `prop_list` / `prop_find` 都支持 `bufnr`）——渲染非当前 buffer 要 `win_execute()`。Neovim 的 extmark API 全带 bufnr。
- **全局按键钩子**：`vim.on_key` 没有对应物。

---

## 五、运行

```bash
cd research/volt
# 渲染（15 项）
vim -Nu NONE -n -es -S volt_route.vim -c 'qa!' && cat /tmp/volt_route_result.txt
# 事件（16 项）
vim -Nu NONE -n -es -S volt_events.vim -c 'qa!' && cat /tmp/volt_events_result.txt
```

`-es` 与 `--not-a-term` 都能跑通。结果文件是覆盖写，重跑前不用清。

---

## 六、踩坑记录（写 volt 式渲染必读——全部实证）

| 坑 | 现象 | 规则 |
|---|---|---|
| **textprop 虚拟文本一行只能一段** | 同行加第二个 text prop，第一个消失 | 多片段用真实文本 + 多个只做高亮的 prop |
| **`strdisplaywidth()` 看不见虚拟文本** | buffer 2 字节 + 虚拟文本 8 字节 → 读 2 | 虚拟文本的列位置只能框架自己记 |
| **显示列 ≠ 字节列** | `中文` = 显示列 4 / 字节 6；鼠标、`getcurpos()` 给字节 | 命中表用显示列，收到字节列先换算 |
| **`prop_remove()` 不收 bufnr** | 传第 4 个参数 → E118 Too many arguments | `prop_remove` 只作用于当前 buffer → `win_execute(win, …)`；`prop_add` 的 bufnr 放 `{props}` 里 |
| **`prop_remove` 的 lnum_end 不收 -1** | `prop_remove({…}, 1, -1)` → E16 Invalid range | 省略 lnum = 从所有行删；用 `id` 精确删一行 |
| **`prop_add` 要求行已存在** | 往第 5 行加 prop 但 buffer 只有 3 行 → E966 | 渲染前保证行数（`while len(getbufline(buf,1,'$')) < row`）——对应 volt 的 `set_empty_lines` |
| **`line('$', buf)` 的第二参是窗口不是 buffer** | 无窗口的 buffer 返回 -1 → `while` 死循环 | 数行数用 `len(getbufline(buf, 1, '$'))` |
| **`nomodifiable` 下 `setbufline` 报 E21** | UI 只读时重绘失败 | 框架用 `setlocal modifiable` 包住重绘 |
| **autocmd 命令串继承 vim9 语境** | `autocmd CursorMoved <buffer> let g:x = …` → E1126 | autocmd 里调 `def`，不写 `:let` |
| **`2sbuffer` 被当 range** | `execute $'{b}sbuffer'` → E1050 | `vertical rightbelow sbuffer {b}` |

---

## 七、距离目标还差什么

1. **响应式内核**：volt 的 `gen_data` / `redraw(section)` 那套"按 section 局部重绘"——`volt_route.vim` 验证了单行原语，section 级的还需封装
2. **组件库**：volt 有 checkbox / progressbar / separator / grid / tabs / table / slider / bar 图 / dot 图。都是纯函数（片段 → 行），**可以直接照搬算法**，只是把 `nvim_strwidth` 换成 `strdisplaywidth()`
3. **hover**：终端 Vim 没有鼠标移动事件——只能做"光标行高亮"，volt 的 `hover.redraw` 那套鼠标掠过效果做不到（本项目已决定先不考虑太多鼠标操作，此项搁置）
4. **主题色派生**：volt 的 `color.lua`（HSL 明度调整）——Vim 没有 HSL 函数，但 RGB 加减可做（`Lighten()` 实证可用）

### 在整体路线里的位置

**路线结论统一记在 `../README.md` 的「UI 路线决策」。** volt 这条线承担两块：

- **buffer 渲染**（统一状态区：待切换 / 排队 / 权限）——借 volt 的模型。它的「分区 + 按区重绘」正适合这种「一块固定区域、多个片段各自更新」的场景。
- **控件**（复选框、进度条、滑块、图表）——借算法，按需实现。

**与 nui 是不同层面，不冲突**：nui 是**组件库**（提供「控件」），volt 是**渲染引擎**（提供「怎么画」）。两者落到 Vim 上是同一套底层——真实文本写进 buffer，textprop 只做高亮。

**更正**：本文早先版本写「本项目目前没有这类需求」，是错的。`../ui-ux/README.md` 的「统一状态区」正是这类需求。目前探针验证了单行原语，section 级重绘还没封装——做状态区时从这里起步。

## 与既有调研的关系

- nui.nvim 那条线见 `../uikit/`（popup 组件层 + 异步）
- 参考库存放在 `.workbuddy/refs/volt`（浅克隆，不入库）
