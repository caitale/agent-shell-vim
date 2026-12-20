# uikit.vim — Vim9 原生 UI 工具包（调研）

用纯 Vim9script 在狭义 Vim 上实现 Neovim UI 库的能力。**对标对象是 nui.nvim**（MunifTanjim，6924 行 Lua，10 个模块）。

**命名（用户 2026-12-20 定）**：库名 `uikit.vim`，autoload 前缀 `uikit#`。调研阶段的临时名是 `vui`，查重后弃用——GitHub 上已有同名的 Vim UI 框架（如 `dmitriic/vui`）和命令行前端（`colbs255/vui`），Neovim 那边还有 `ui.kit`。`uikit.vim` 在 GitHub 上无同名仓库，Vim 运行时与帮助文档里也不占用 `uikit` 前缀。已知代价：`uikit` 一词被 Apple UIKit 和前端框架 UIkit 占据，搜索引擎里需加「vim」限定。

nvzone/volt 那条线（响应式 buffer 渲染 / 事件）已分开调研，见 `../volt/`。

**整体路线决策**（弹窗 / buffer 渲染 / 树形表格 / 窗口布局各走哪条线）统一记在 `../README.md` 的「UI 路线决策」——本文只负责 nui 这条线和 vim-quickui 的实测。

**结论：可行。** 两层能力实证通过：

| 层 | 对标 | 验证 | 结果 |
|---|---|---|---|
| 组件层（popup 载体） | nui.nvim 的 Popup / Menu / Input | `test_uikit.vim` | 12/12 |
| 异步（job 回调驱动 UI） | nui 的 event / autocmd | `uikit_async.vim` | 9/9 |

---

## 一、uikit 组件层（对标 nui.nvim）

### 设计模式

```
组件 = 状态 dict（闭包捕获）
     + popup API（渲染载体）
     + Vim9 闭包（filter/callback 事件分发）
上层插件 → import uikit → 声明式传配置 + 闭包订阅事件 → 拿到组件句柄操作
```

- 零依赖：不用 Lua/Python/外部进程，仅 popup API + Vim9script
- 返回句柄模式：`m.winid()` / `m.key()` / `m.select()` / `m.close()`（nui 同款风格）

### 组件清单（v0）

| 组件 | 能力 | 测试 |
|---|---|---|
| `uikit.Menu()` | j/k 导航、CR 选择、Esc 取消、选中标记渲染 | 5 项 |
| `uikit.Input()` | 逐字符输入、BS 删除、CR 提交、Esc 取消 | 4 项 |
| `uikit.Popup()` | 只读展示、set_text 动态更新、关闭回调 | 3 项 |

`demo_agent_picker.vim`：Menu 选 agent → 级联弹 Input 收 prompt（ACP 客户端的权限审批 / agent 选择可直接套用）。

### 异步：job 回调驱动 UI（`uikit_async.vim`，9/9）

原路线图标"待验证"的这项，现在有实证——**可行**：

- `job_start()` 的 `out_cb` 里直接重绘 buffer 行（模拟 ACP 的 `agent_message_chunk` 到达）：3 个 chunk 各到达一次、各重绘一行，textprop 挂对。
- 回调里更新 popup 文本（`uikit.Popup().set_text`）：成功。
- timer 回调驱动 UI 刷新：成功。

### nui.nvim 的完整组件面 vs 本原型

| nui 模块 | 行数 | 本原型 | Vim 上的载体 | 难度 |
|---|---|---|---|---|
| popup | 1190 | ✅ `Popup` | `popup_create()` | 已完成 |
| menu | 377 | ✅ `Menu` | popup + filter | 已完成 |
| input | 174 | ✅ `Input` | popup + filter | 已完成 |
| text / line | 114 / 80 | ❌ | 纯函数（拼带高亮的片段） | 低——`../volt/volt_route.vim` 已有等价物 |
| tree | 1051 | ❌ | buffer + 缩进渲染 + 折叠状态机 | 中 |
| split | 555 | ❌ | `:sbuffer` / `win_execute` | 中——Vim 没有浮动分屏，只能用真分屏 |
| layout | 1296 | ❌ | 窗口布局状态机 | 高——Vim 没有 `nvim_win_set_config` 的任意定位 |
| table | 846 | ❌ | 纯函数（列宽计算 + 边框） | 中 |
| object / utils | 170 / 1071 | — | 工具函数 | 低 |

nui 的 `Split` / `Layout` 依赖 `nvim_open_win` + `win_set_config`（任意位置、任意尺寸的浮动窗口）。**Vim 的 popup 只能是弹出层，不能当持久分屏用**——这两项在 Vim 上要么降级成真分屏，要么不做。

---

## 二、运行

```bash
cd research/uikit
# 组件层测试（12 项）—— --not-a-term 与 -es 都能跑
vim --not-a-term -Nu NONE -n -S test_uikit.vim && cat /tmp/uikit_test_result.txt
# demo：Menu → Input 级联
vim --not-a-term -Nu NONE -n -S demo_agent_picker.vim && cat /tmp/uikit_demo_out.txt
# 异步（9 项）
vim -Nu NONE -n -es -S uikit_async.vim && cat /tmp/uikit_async_result.txt
```

volt 那条线的探针已搬到 `../volt/`，跑法见那边的 README。

---

## 三、踩坑记录（Vim9 写 UI 框架必读——全部实证）

### 已有（v0）

| 坑 | 现象 | 规则 |
|---|---|---|
| **dict 字面量内多行闭包块** | `{ picked = t }` 写在 dict 值位置 → 解析灾难，后续行被吞 | 闭包体必须是单表达式；要写状态就调用顶层 def 转发 |
| **lambda 不支持赋值表达式** | `(i, t) => (record.picked = t)` → E110 | 回调写状态：`on_select: (i, t) => OnSel(i, t)` + 顶层 `def OnSel` |
| 闭包跨作用域引用 def | `(t) => SetPicked(t)` 若 SetPicked 非顶层 → E117 | 回调 def 必须放 script 顶层 |
| dict 成员闭包调用语法 | `call(m.key('j'))` → E119 | Vim9 用 `m.key('j')` 直接调用 |
| 切片 `[:-2]` | E1004 冒号空格 | 写成 `[ : -2]` |
| `-es` 模式 popup 的早期观察 | v0 时记录过挂死 / 静默；2026-12-20 复测 `test_uikit.vim` 在 `-es` 与 `--not-a-term` 下都是 12/12 | 测试优先用 `--not-a-term`；若在 `-es` 下出现静默，先换启动方式排查 |

### 本轮新增

| 坑 | 现象 | 规则 |
|---|---|---|
| **legacy 字典的裸键** | `prop_type_add('X', {highlight: …})` → E121 `Undefined variable: highlight`，**而且不中止脚本**——后面 `prop_add` 报 E971 type 不存在，探针静默中断、读数全空 | legacy 里键必须带引号 `{'highlight': …}` 或用 `#{highlight: …}`；vim9 里裸键合法 |
| **`def` 参数名撞脚本级变量** | `def F(j: job)` + 顶层 `var j` → E1168。本轮**栽了 6 次** | `def` 参数一律加 `_` 前缀（`_j` / `_ch`）或与顶层变量不同名 |
| **内建函数返回值不能直接 `.key`** | `job_status(j).status` → E488 Trailing characters | 先落变量：`var st = job_status(j)` 再 `st.status` |
| **`job_status()` 在 vim9 里返回类型被声明成 string** | `var js: dict<any> = job_status(j)` → E1012 Type mismatch；不加类型则 `.status` → E1229 | **别用 `job_status()` 轮询**——用 `exit_cb` 设标志当状态锚（本就是项目纪律） |
| **`out_cb` 的签名是 `(channel, msg)`** | 写成 `(job, channel, data)` 三参 → E119 Not enough arguments（**不是** vim9 的限制，是签名错） | `out_cb: (channel, msg)`；`exit_cb: (job, status)`。msg 可能是 string 或 `list<string>` |
| **vim9 的 `def` 可以直接当 job 回调** | `out_cb: OnOut` 与 `out_cb: function('OnOut')` 都通 | 原路线图"待验证"项——可行 |
| **没有 `timer` 类型** | `def OnTick(t: timer)` → E1010 Type not recognized | `timer_start()` 返回 number |
| **`prop_remove()` 不收 bufnr** | 传第 4 个参数 → E118 Too many arguments | `prop_remove` 只作用于当前 buffer → `win_execute(win, …)`；`prop_add` 的 bufnr 放 `{props}` 里 |
| **`prop_remove` 的 lnum_end 不收 -1** | `prop_remove({…}, 1, -1)` → E16 Invalid range | 省略 lnum = 从所有行删；用 `id` 精确删一行 |
| **`prop_add` 要求行已存在** | 往第 5 行加 prop 但 buffer 只有 3 行 → E966 | 渲染前保证行数（`while len(getbufline(buf,1,'$')) < row`）——对应 volt 的 `set_empty_lines` |
| **`line('$', buf)` 的第二参是窗口不是 buffer** | 无窗口的 buffer 返回 -1 → `while` 死循环 | 数行数用 `len(getbufline(buf, 1, '$'))` |
| **autocmd 命令串继承 vim9 语境** | `autocmd CursorMoved <buffer> let g:x = …` → E1126 Cannot use :let | autocmd 里调 `def`，不写 `:let` |
| **`2sbuffer` 被当 range** | `execute $'{b}sbuffer'` → E1050 Colon required before a range | `vertical rightbelow sbuffer {b}` |

textprop 虚拟文本的三个坑（一行只能一段、宽度函数看不见、显示列 ≠ 字节列）属于 volt 那条线，记在 `../volt/README.md` 第六节。

`uikit_async.vim` 自带一份 `RenderRow`（与 `../volt/volt_route.vim` 的同源），上表里 `prop_*` 的几条它都会踩到。

---

## 四、生态先例：vim-quickui（2026-12-20 实测）

Vim 生态里已经有一个成熟的同类库 **vim-quickui**（skywind3000），和本调研想做的高度重叠。源码读数（`.workbuddy/refs/vim-quickui`，HEAD `48aaa49`，2026-06-30）：

| 项 | 读数 |
|---|---|
| 体量 | 12585 行 VimScript，21 个 autoload 文件 |
| 方言 | 基本是 legacy（只有 `palette9.vim` 一个文件用 vim9script） |
| 版本 | `g:quickui_version = 1.4.3`；声明支持 Vim 8.2+ / Neovim 0.4+ |
| 控件 | menu / listbox / dialog（7 种控件类型）/ input / confirm / context / textbox / preview / terminal |
| 底层 | Vim 上走 `popup_create`；Neovim 上走浮动窗口 |
| 依赖 | 无 Python / Lua 硬依赖（仅 `textbox` 执行命令时可选 Python 模拟 `system()`） |
| 维护 | 2026-06 仍有提交 |

### 本项目环境下的实测（`probe_quickui.vim`）

| 场景 | 结果 |
|---|---|
| 单次调用阻塞控件（confirm / input） | **10/10 稳定**——返回值、取消路径、vim9 顶层 / def 里直接调都正常 |
| 窗口底层链路（建窗 → 高亮 → 重绘 → 关窗） | 正常 |
| **同一进程内连续打开第二个控件** | **0/16 返回**——静默不返回，exit 0 或 1，无报错 |
| 回调式控件（listbox） | 不阻塞；headless 下回调来不及触发 |
| 真终端下连续调用 | **未验证**（无头环境开不了终端） |

连续调用失败是**确定性**的，不是间歇。推断原因：上一个弹窗的关窗回调延迟触发，掉进下一次调用的栈里（在 listbox → input 的组合上直接观察到，报 `E119`）。

### 这对本项目意味着什么

- **真实使用**（有终端、一次一个弹窗）大概率没问题——但**没有实证**。
- **自动化测试是硬伤**：本项目的权限确认、会话选择都要在 headless 测试里驱动，而 quickui 在 headless 下一个进程只能可靠开一个弹窗。

---

## 五、距离目标还差什么

### 对标 nui.nvim

1. **Tree**（neo-tree 的核心）——buffer 内滚动列表 + 层级渲染 + 折叠状态机，纯增量工作
2. **Table**——列宽计算 + 边框，纯函数（volt 的 `table.lua` 是现成参考）
3. **Split / Layout**——Vim 没有浮动分屏和任意窗口定位，只能降级成真分屏（`:sbuffer` + `win_execute`）；nui 的 `Layout.Box` 那种嵌套布局在 Vim 上做不到等价
4. ~~鼠标支持~~——已降级：Vim 生态先不考虑太多鼠标操作，键盘路径完整即可

volt 那条线还差什么，见 `../volt/README.md` 第七节。

### 架构建议

**路线结论不在本文，统一记在 `../README.md` 的「UI 路线决策」。** 与本文相关的三条：

- **弹窗：自己写**，接口风格借 nui。`uikit.vim` 的 3 个组件 12/12 稳定，按需加（下一个：可搜索列表）。
- **树形 / 表格：借 nui 的 tree / table。** 源码读数——`tree/init.lua` 只用 4 处 Neovim 专有接口（全是「窗口 / buffer 是否有效」「取光标行」），`table/init.lua` 只用 3 处（其中 2 处是 extmark，可用 textprop 替代）。**这是 nui 里最好搬的部分**，比弹窗布局容易得多。
- **窗口布局：不做。** Vim 没有任意定位的浮动窗口，`split` / `layout` 做不到等价，用原生分屏。

**为什么不用 vim-quickui**：headless 下同进程连续开第二个控件 0/16 返回（第四节），与本项目的测试驱动直接冲突；且是 1.2 万行 legacy 脚本。它的交互手法值得借——每个键都有 Ctrl 版本、记住上次光标位置、预览窗移开自动关。

**更正**：本文早先版本写「框架级投入目前没有需求支撑」，是错的。对照 `../ui-ux/README.md`，树形列表（changed-files 面板）和统一状态区都是真实需求，弹窗覆盖不了——它们分别落在 nui 的 tree 和 `../volt/` 的 buffer 渲染上。

鼠标操作：用户已明确**Vim 生态可先不考虑太多鼠标操作**。现有组件的键盘路径完整，鼠标只保留点击。

## 与既有调研的关系

- 承接 `../acp-spike/`：ACP 协议闭环已验证（7/7 PASS）
- 本框架补齐 UI 层：ACP Vim 插件 = 协议核心 + uikit 权限弹窗 / agent 选择器
- 参考库存放在 `.workbuddy/refs/`（nui.nvim、volt、vim-quickui 的浅克隆，不入库）
