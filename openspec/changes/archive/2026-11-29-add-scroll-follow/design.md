# Design: add-scroll-follow

## Context

04f7f64 修复流式拼接后，长回复行在 buffer 内正常增长，但窗口视图停在原地。聊天窗是 nofile buffer + 手动滚动，无任何 autocmd 驱动跟随。Vim 无「stick to bottom」原生概念，需在渲染追加路径上主动判定与滚动。

## Goals / Non-Goals

**Goals**：尾部跟随 + 上翻打断 + 回底恢复 + headless 静默，全在 render.vim 内闭环；连带修复既有 win_execute 窗口号 bug（D0）。

**Non-Goals**：`scrollbind`/cursorline 联动其他窗口；`zt/zz/z-` 重定位策略配置（固定 bottom 对齐，后续按反馈加）；输入区光标跳转逻辑变更（D5 只做仲裁不改语义）。

## Decisions

### D0：win_execute 统一走 win_getid（评审 B1 实验裁决，2026-11-29 两环境实测）

`win_execute()` 的参数是 **window-ID**，不是 `bufwinnr()` 返回的窗口号——传窗口号在 **-es 与 --not-a-term 两环境实测均为静默 no-op**（标记不落、光标不动）。

**连带发现（既有代码带病）**：render.vim 现存的 `win_execute(w, ...)` 调用点（Open 的 SetupWindow 键位/折叠/高亮注册、SendInput 发送后的光标定位）全部传窗口号——**从未生效**。用户未感知是因为 `<CR>` 发送走 `<ScriptCmd>` 映射不依赖 win_execute，而窗口局部设置在手动打开聊天窗的场景下"看起来正常"（实际 foldmethod/marker 映射未注册）。本 change 一并修复：全部调用点统一 `win_execute(win_getid(w), ...)`。

### D1：跟随判定——视图底行锚，非光标锚

判定「是否在尾部」用**窗口底行 `line("w$")`** 而非光标行 `line(".")`：

```
跟随激活 ⇔ line("w$") >= 总行数 - 容差
```

- 容差 1 行：视图底部就是 buffer 尾（或差一行，插入瞬间的中间态）
- 光标可在视区内自由移动（查看/复制），不触发打断——打断只看**滚动位置**，这是聊天 UI 的通用语义（用户上翻 = 滚动离开尾部）
- **采样执行域（评审 W1）**：`line("w$")` 必须在目标窗口上下文内求值（`win_execute(win_getid(w), 'let g:t = line("w$")')`）——回调驱动时脚本当前窗口是任意窗口，直接读会读到别的窗口
- **行内增长不触发滚动（评审 W2）**：token 级流式的多数 chunk 只改行内容（行数不变），无扩视区需求；判定仅对**行数变化**的事件（LogLines 插入 / StreamChunk 起新行）采样执行，`G` 幂等无害
- 窗口光标与视图联动在 Vim 中自动（光标移出视区会拉动视图）——上翻打断本质是 `line("w$") < 总行数 - 容差`

**追加后动作**（跟随激活时）：`win_execute(win_getid(w), 'normal! G')` 光标压到最后一行，视图自然滚底。不直接算 `N G`（行号变化后 `G` 是唯一稳定锚）。

### D2：判定与滚动的触发点——集中两追加路径，每 chunk 一次

render.vim 内全部内容追加最终走 `LogLines()`（历史插入）与 `StreamChunk()`（流式行增长）两个入口；**两入口共用一个 `FollowTail()` 出口**：

- `LogLines()` 插入后：跟随激活则滚到 `input_lnum + 1`（输入区首行——buffer 语义底部）
- `StreamChunk()` 出口：跟随激活则 `G`（流式行就是最新内容）——**在函数出口调用一次，不在多段循环内逐段调**（评审 W5：含 `\n` 的 chunk 循环 appendbufline N 段，逐段 G 是 O(N) 窗口命令开销）
- 判定在**追加前**采样（追加会改变总行数，事后判必假），滚动在追加后执行

### D3：无窗口与不可见窗口静默

`bufwinnr(b) == -1`（headless）直接跳过——无视图可跟随。沿用 M1 以来的 bufwinnr 实测模式（`:vsplit` 在 -es 下实际成功的坑已入册，判定以 bufwinnr 为准）。

### D4：不引入 timer/autocmd

跟随只在**追加时机**判定（被动触发），不做 CursorMoved autocmd 状态机——打断是「追加前判定不在尾部」的自然结果，无需监听用户滚动。代价：用户上翻后内容停止增长期间无状态变化（本来也无需动作）。零新增事件源，每 chunk 增加一次窗口上下文求值（量级可忽略）。

### D5：光标语义与既有场景的仲裁（评审 B3.2）

既有「流式消息不打断输入区」场景承诺「输入区内容与光标位置保持不变」——该场景的用户预期是**在输入区编辑**时光标不被拽走。跟随激活时 `G` 把光标拍到底部与该承诺的冲突仲裁：

- **输入区有内容且用户在编辑**（insert 模式或光标位于分隔线下方）：跟随退化为「只滚视图不动光标」——用 `win_execute(wid, 'normal! Gz-')` 替代？不可行（G 必动光标）。实际方案：跟随激活时光标若在输入区（`line(".") > input_lnum`），滚动目标改为 `execute 'normal! ' . input_lnum+1 . 'G'` 后**把光标放回输入区原行**（行数偏移=插入行数，可精确恢复）
- 输入区空（常态：流式输出期间用户多数没在打字）：`G` 直落，光标停在最新内容行——阅读姿态
- spec 侧：「常驻输入区」requirement 的场景显式 MODIFIED 声明此例外（见 delta）

## Risks / Trade-offs

- **`normal! G` 改光标位置**：跟随语义要求光标随行——D5 仲裁了输入区编辑场景（光标恢复），纯阅读场景光标随行是期望行为。
- **插入式 LogLines 的滚动目标**：历史插到分隔线上方，视觉底部是输入区——滚到 `input_lnum+1` 而非历史尾，符合「输入区常驻尾」的 M1 结构语义。
- **测试锚（评审 B2/B3 修订）**：-es 下上翻态 `line("w$")` 会返回 0（显示区陈旧），断言锚改用**光标锚**（`line(".")` 经 window-ID 通道采样）判定跟随是否发生——跟随必动光标（G），上翻打断时光标留在用户位置，语义等价且 -es 稳定。
- **diff Review / steering 的窗口光标交互**：FollowTail 光标动作与 diff.vim Review 的窗口定位假设无叠加（Review 操作前调 EnsureWindow 定位，FollowTail 只在追加时机触发，两者时序天然分离）；后续真出问题按 backlog 处理。
