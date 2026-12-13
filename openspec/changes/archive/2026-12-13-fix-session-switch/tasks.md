# Tasks: fix-session-switch

## 1. ④ 流式续行的重复计数（独立 bug，先做——③ 的夹具依赖它）

- [x] 1.1 `render.vim` `StreamChunk`：续行循环里把 `appendbufline(b, stream_lnum + i - 1, segs[i])` 改为「先 `stream_lnum += 1` / `input_lnum += 1`，再 `appendbufline(b, stream_lnum - 1, segs[i])`」。`i == 0` 分支（改当前行）与 `grew_rows` 的赋值不动
- [x] 1.2 新文件 `t/test_stream_newlines.vim`（Dispatch 直喂，不依赖 mock 的流式夹具）断言：
  - `stream_multi_newline_keeps_sep`：一条含 3 个换行的 chunk（`A1\nA2\nA3\nA4`）→ 四段各成一行、全在分隔线之上，`index(lines, '── input ──')` 之后无非空行
  - `stream_blank_line_mid`：接续 `"B1\n\nB3"` → `A4B1` / 空行 / `B3`
  - `stream_trailing_newline`：`"C1\n"` → 多一个空续行，分隔线锚点不漂移
  - `stream_interrupted_then_new_block`：流式块开着（`"LIVE-1 "` + `"LIVE-2\n"`）→ `user_message_chunk` 打断 → 三条含 ≥2 换行的 `agent_message_chunk` → 迟到的实时 chunk 开新块。断言：**没有任何一行是「分隔线与正文粘连」**（`stridx(line, '── input ──') >= 0 && line !=# '── input ──'` 为 0 条），分隔线之下非空行为 0——修复前的坏形状
  - `stream_input_lnum_matches_real_sep`：以上每一步后，`SendInput()` 读到的输入区恒为空（锚点与真实分隔线一致的端到端证据）
- [x] 1.3 **盯住 `t/test_scroll_follow.vim`**：评审 N4 指出该文件第 74 行附近有一条断言一直在悄悄触发这个 bug（修复前 `input_lnum` 虚高）。跑它，若读数变化，判断是「修复后更准」还是回归，并在断言旁注明
- [x] 1.4 挂进 `t/run.sh`

## 2. ① 会话标识回退到请求

- [x] 2.1 `session.vim` `HandleLoadResult`：`new_sid = r->get('sessionId', '')`；**先判类型**——`type(new_sid) != v:t_string` 置 `''`（JSON null → `v:null`，直接赋给 string 变量报 E1012，评审 W2 实测）；为空时回退 `loading_entry->get('sessionId', '')`；仍为空才报错并保持当前会话不变（这条早退路径也要关窗、清 `loading_entry` / `load_from_registry`）。删除「load 响应缺 sessionId（…id 显示沿用旧值）」的降级警告
- [x] 2.2 「已恢复会话」日志用回退后的 `new_sid`，且**在清空 `loading_entry` 之前**取

## 3. ③ 回放抑制（design D2 / D3 / D5）

- [x] 3.1 `session.vim`：`var suppressing_replay = false`、`var replay_timer = 0`；`def EndReplaySuppression()`（关窗 + 停定时器，幂等）；`def ReplayTimeout(_: number)`（开头 `replay_timer = 0`，`if !suppressing_replay | return | endif`，关窗并打 `[SESS]` 提示）；`export def IsSuppressingReplay(): bool`（测试观察用）；`def IsReplayKind(st: string): bool`——名单：`user_message_chunk` / `agent_message_chunk` / `agent_thought_chunk` / `tool_call` / `tool_call_update` / `plan`
- [x] 3.2 `LoadEntry`：先 `EndReplaySuppression()`（停上一个定时器）→ `SendRaw` → **发送成功后**才 `suppressing_replay = true` 并起兜底定时器。复审建议：`protocol.Send` 的 `ch_sendraw` 在桥猝死时可抛异常，开窗放在它成功之后，抛异常时不会遗留挂窗。超时**每次开窗时读取** `g:agent_shell_replay_timeout`（`exists()` 判默认 3000——vim9 下直接读未定义的 `g:` 报 E121）；回调 `(t: number) => ReplayTimeout(t)`（对照既有 `DequeueFire` 的写法）。**超时提示走 `[SESS]`、用中性文案**（如「会话加载响应较慢，已结束回放抑制」）——load 成功但慢于 3 秒时会先看到这条、再看到「已恢复会话」，写成报错会误导
- [x] 3.3 `HandleUpdate`：`if suppressing_replay && IsReplayKind(st)` → `render.EndStream()` 后 `return`。**没有别的关窗判断**——`available_commands_update` 是普通更新，照常走渲染与 `avail_cmds` 缓存
- [x] 3.4 **关窗点全集**（design D3，任一触发即关）：
  - `HandleLoadResult` **开头**（load 成功——主路径）。复审确认：`HandleResponse` 的 `if id == id_load` 不校验 result 形状，`{}` / `v:null` 都会进到这里，不会落到「未知形状：静默」分支
  - `HandleResponse` 的 `id == id_load` 错误分支（load 失败）
  - （`LoadEntry` 的 `SendRaw` 失败：窗口还没开，无需关）
  - `FirePrompt` / `FireSteer` / `HandleSteerResult`——**确认发出之后**（`if !SendRaw(…) return` 之后、`EchoUser` 之前）。评审 W4：空闲态转向走 `FireSteer` 或首探→`HandleSteerResult`，都不经过 `FirePrompt`，不补会吞掉新一轮的回答。`HandleSteerResult` 本身不发送，关窗放函数开头即可；`startedNewTurn` 时序成立——stdout 按行同步分发，关窗先于该轮的第一条 chunk
  - `session/new` 的两个响应分支（握手段 `id == id_session_new`、形状判别段的主动 new）——在调 `LoadEntry` 之前
  - `Stop()`
  - 定时器
- [x] 3.5 **`ResetSessionState()` 不碰窗口**（design D5）——保持它只清队列 / 附件 / usage / 取消状态 / 回显位

## 4. 夹具（design D6）

- [x] 4.1 `mock_agent.py` `handle_load` **默认形态改为「先回放、后 `respond`」**——对齐真实桥（现在相反，评审 B2）。回放文本仍是「已恢复 mock 会话」
- [x] 4.2 新增三个环境变量：
  - `MOCK_LOAD_SHAPE=pi`：响应不带 `sessionId`（keys 仅 `modes` / `configOptions`）
  - `MOCK_LOAD_REPLAY=full`：回放 3 轮（`HIST-REPLAY-n` 的 user + **含 ≥2 个换行**的 agent 消息）→ `respond`
  - `MOCK_LOAD_TIMEOUT=1`：既不回放也不响应（测定时器兜底）
- [x] 4.3 mock 回放时 `self.sid` 设为目标会话（既有 N8：回放的 chunk 带正确 `sessionId`）

## 5. 既有测试的语义变更

- [x] 5.1 **`t/test_protocol_session.vim` 的 `sess_load_success`**（评审 B2）：现在死等「已恢复 mock 会话」并硬断言它出现——那是回放，修复后被抑制。改为等「已恢复会话：可恢复的会话」、断言 `SessionId() ==# 'sess_mock_known'`、并断言「已恢复 mock 会话」**不**出现。原处注明：spec「会话恢复加载」的语义变更，不是回归
- [x] 5.2 排查其他依赖 mock load 行为的断言（`sess_*`、`AgentSessionLoad` 相关），逐条判断是语义变更还是回归

## 6. 新测试

- [x] 6.1 新文件 `t/test_session_switch.vim`。**环境变量在子进程启动时读取**，按 `test_steer_modes.vim` 的模式分多进程跑（`MOCK_LOAD_SHAPE` × `MOCK_LOAD_REPLAY` / `MOCK_LOAD_TIMEOUT`），或测试内 `AgentStop` + `let $MOCK_… = …` + `AgentStart`。计数断言一律 `len(filter()) == N`：
  - **`pi` + `full`（真实 pi 形态）**：
    - `switch_sid_correct`：load 后 `SessionId()` == 请求的 `sessionId`（修复前为旧 id）——pi_full 与 claude 两个 case 共用此名
    - `switch_no_warning`：聊天里「load 响应缺 sessionId」0 条
    - `switch_replay_not_rendered`：回放文本 `HIST-REPLAY-` 在聊天里 **0 条**——在 `switch_then_prompt_works` **之前**断言，且之后发的消息**不含** `HIST-REPLAY-` 字样（防误判）
    - `switch_restored_line_shown`：「已恢复会话」恰一条
    - `switch_window_closed`：load 流程结束后 `IsSuppressingReplay()` 为 false
    - `switch_sep_intact`：回放（含多行 agent 消息）之后，分隔线行恰为 `── input ──` 原样、其下无非空行——①③④ 的组合验证
    - `switch_then_prompt_works`：load 后发消息 → 正常得到回答，`[你]` 回显恰一条
  - **默认形态（claude 形态，改后的 mock）**：`switch_uses_response_id`（case `forked`，`MOCK_LOAD_SHAPE=forked` 让响应带**不同**的 id——默认形态下响应 id == 请求 id，区分不了「用了响应的」还是「回退到请求的」）；`switch_default_replay_suppressed`——默认那一条回放也不显示
  - **`MOCK_LOAD_TIMEOUT=1`**（超时调到 400ms）：`replay_timeout_closes_window`——等到超时 → `IsSuppressingReplay()` 为 false，出现超时提示
  - **发消息关窗**：`replay_prompt_closes_window`——窗口开着时发消息 → 窗口关闭，后续回答正常显示。进入前把超时调大（5000），防止没发消息就先超时造成假通过
  - **转向关窗**（评审 W4）——两条路径各一条，**mock 默认 `steer_mode == 'unknown'`，直接转向走的是首探不是 `FireSteer`**（复审 CONCERN）：
    - `steer_closes_replay_window`（case `steer_probe`）：未热身态，窗口开着时 `SteerText` → 走首探 → `HandleSteerResult` 关窗。断言窗口关闭、该轮回答正常显示
    - `steer_closes_replay_window`（case `steer_native`）：显式构造 native——自定义 preset 配 `'steering': 'native'`（参考 `t/test_steer_modes.vim` 的 preset_none 场景），窗口开着时 `SteerText` → `FireSteer` 关窗
  - **load 失败关窗**（评审 B4）：`load_fail_window_closed`——load `sess_mock_expired`（-32602）→ `IsSuppressingReplay()` 为 false，无超时提示
  - **new 关窗**：`new_closes_replay_window`——load 后立刻 `:AgentSessionNew` → 窗口关闭
  - **自动恢复链**（评审 B1 的直接验证）：`autoload_chain_replay_suppressed`——登记会话后 `AgentStop`，无参 `:AgentSessionLoad` 触发自动启动 → 握手会话的 `[CMD]` 照常显示、登记会话的回放 0 条、窗口最终关闭
- [x] 6.2 `[CMD]` 断言：mock 的 `handle_load` **不推** `available_commands_update`，所以 load 之后聊天里只有握手那 **1 条**。断言写成 `== 1`（证明关窗信号本身没被吞）——**不要**写 `== 2`，那是按已废弃的方案想的；也不要给 mock 补推，真实桥的 commands_update 在 load **响应之后**，与窗口无关
- [x] 6.3 挂进 `t/run.sh`
- [x] 6.4 全量 `./t/run.sh` 两连跑 + **按断言名对账**（`sort -u` 后 `comm`；基线 252，唯一缺 `sess_mode_unknown`）

## 7. 文档、verify 与归档

- [x] 7.1 README：配置项表补 `g:agent_shell_replay_timeout`；会话管理一节说明「切换后不重显示历史（agent 侧上下文完整）」
- [x] 7.2 openspec validate + verify（三维；重点核对 6.1 声明的每条断言名都存在于结果文件）→ archive → 合并 spec delta（session-management MODIFIED、chat-ui 两条 MODIFIED、acp-session MODIFIED）
- [x] 7.3 真机复测（`t/probe_real_load.vim`，claude + pi）：**pi 的 `load_restores_context` 要在修复后真正通过**（锚在 load 之后新增区段内、不跨行匹配——上次是历史回放造成的假通过）；两桥切换后聊天窗无回放、分隔线完好
- [ ] **（未完全覆盖）真机确认抑制名单**（design Risks）：load 一个**含工具调用**的会话，看回放里是否出现 `tool_call`、是否被正确抑制、`diff` 队列有没有被历史编辑污染。
  - 2026-12-13 复测：四次会话都是纯问答，回放里实际见到的是 user/agent_message_chunk + **agent_thought_chunk**（claude，已被正确抑制）；`tool_call` / `tool_call_update` / `plan` 三种**仍未实证**——需要一个真调过工具的会话才能验
- [x] 7.5 更正 Backlog：README 与备忘里「后台保活多会话（切换不停轮次）」的描述是错的——切换本就不重启进程。补记评审 W6 发现的两个独立缺陷（`ContextChanged` 与流式块的摩擦、`id_set_mode` 错误分支缺 `return`）
- [x] 7.6 提交 → push → CI 绿（按 headSha 核对 run）。**不要把工作区里 openspec 工具链的自我迁移（`.pi/` → `.agents/`、`config.yaml` 的 `skillsScope`）混进这次提交**——那是 12-12 晚上工具自己动的，与本 change 无关，单独处理
