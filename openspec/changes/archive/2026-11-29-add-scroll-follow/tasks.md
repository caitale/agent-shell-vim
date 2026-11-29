# Tasks: add-scroll-follow

## 1. render 层

- [x] 1.1 render.vim：`FollowTail()`——追加前在目标窗口上下文采样 `line("w$")`（经 win_getid 通道，评审 W1）；激活判定 `w$ >= 总行数 - 1`；激活时追加后滚到 `input_lnum+1`（LogLines）或 `G`（StreamChunk 出口，每 chunk 一次，评审 W5）；bufwinnr==-1 静默跳过；输入区光标恢复（D5：`line(".") > input_lnum` 时行数平移回输入区原行）
- [x] 1.2 **连带修复（D0 评审 B1 实验裁决）**：render.vim 全部 `win_execute(w, ...)` 改 `win_execute(win_getid(w), ...)`（Open/SetupWindow 的键位与折叠注册、SendInput 光标定位）——既有调用窗口号在 -es/--not-a-term 双环境实测均静默 no-op；修复后 headless 测试须验证无新增报错（键位注册路径首次真正执行）
- [x] 1.3 StreamChunk 行内增长（setbufline 不增行）不调 FollowTail（评审 W2：判定仅对行数变化事件）；含 `\n` 的 chunk 出口一次

## 2. 测试

- [x] 2.1 新场景 t/test_scroll_follow.vim：**先开窗**（`AgentOpen`/显式 vsplit，评审 W3：既有 103 断言全在无窗分支，跟随主路径需自己开窗）；断言用**光标锚**（经 win_getid 通道采样 `line(".")`，评审 B2：-es 上翻态 w$ 读 0 不可靠）——流式追加后光标到最新行（跟随生效）；`normal! gg` 上翻后新追加光标留在用户位置（打断生效）；`G` 回底后恢复跟随；场景结束清理窗口（防污染既有测试）
- [x] 2.2 headless 无窗口场景不报错回归（既有 103 断言全绿即覆盖；1.2 连带修复后重点观察无新红）
- [x] 2.3 `./t/run.sh` 两连跑全绿（103+新增）

## 3. 文档、verify 与归档

- [x] 3.1 README：UI 说明节补跟随行为一句话（上翻即停、G 回底恢复，无配置项）
- [x] 3.2 openspec validate + verify（三维：Completeness/Correctness/Coherence）→ 处理发现 → archive
- [x] 3.3 提交 → push → CI 绿
