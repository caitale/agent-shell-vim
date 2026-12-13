# Design: fix-busy-and-ctx-anchors

## Context

两个独立缺陷，各自已用 mock 复现、修法已验证。没有共同根因，各自独立修。

- **A**：`session.vim` `HandleResponse` 的错误分支链末尾是 `BusyClear()`。`id == id_steer` 有 `return`（不走末尾），`id_set_mode` / `id_load` / `id_list` 三处没有
- **B**：`render.vim` `ContextChanged` 原地替换 `[CTX]` 块时只调 `input_lnum`。`render.vim` 有**三个**行号锚：`input_lnum`（分隔线）、`stream_lnum`（流式块）、`tool_blocks`（各工具块摘要行）——后两个在块上方增删行时都会失步

### B 的完整情形表（Dispatch 直喂实测，修前）

| # | 情形 | 分隔线完好 | 后续 chunk / 更新写对位置 |
|---|---|---|---|
| 1 | `[CTX]` 变矮（移除 1 项），块在流式块上方 | **0** | 否——写到分隔线上 |
| 2 | `[CTX]` 变高（加 1 项），块在流式块上方 | 1 | **否** |
| 3 | `[CTX]` 清空（3 → 0），块在流式块上方 | 1 | **否** |
| 4 | 对照：`Log` 在流式块**下方**插一行 | 1 | 是 |
| 5 | 对照：`[CTX]` 块在流式块**下方**时增删 | 1 | 是 |
| 6 | `[CTX]` 变高，块在**工具块**上方 | 1 | **否——`setbufline` 覆盖了 `[CTX] 2. b.txt` 那一行**，真工具块仍停在 pending |

**结论**：流式块 / 工具块上方的 `[CTX]` 块高度一变就错，两个方向都错；它们下方的任何插入都安全。修法只需处理「锚在旧块下方」。情形 6 的后果最重——静默覆盖已有内容。

## Goals / Non-Goals

**Goals**：被拒的模式切换不影响进行中的轮次；待发区增删后流式输出位置始终正确。

**Non-Goals**：给 `:AgentMode` 加 busy 守卫（轮次中切模式是合法需求，由 agent 决定接受与否）；`Log` / `LogLines` 的插入路径（实测安全）。

## Decisions

### D1（A）：三个独立于轮次的请求，错误分支各加 `return`

```vim
elseif id == id_list
  render.Log('ERR', …)
  return    # 不走末尾 BusyClear
elseif id == id_load
  …（既有的失效条目处理）
  EndReplaySuppression()
  return    # 不走末尾 BusyClear
…
elseif id == id_set_mode
  render.Log('MODE', …)
  return    # 不走末尾 BusyClear
```

- **为什么 `return` 是对的**：这些请求独立于轮次，它们的失败说明不了轮次的任何事。落到底部的 `BusyClear()` 是把「请求失败」误当成「轮次结束」
- **`BusyClear()` 的副作用决定了这个 bug 的分量**：它不只清 busy——还 `EndStream`、清取消状态、清回显位、**触发队列出队**。所以误清的代价是「进行中轮次的一整套状态被清」
- **为什么是加三个 `return` 而不是重构**：彻底的做法是让 `FirePrompt` 记下 prompt 的 id、`else` 分支据此判断是不是轮次请求。但那要改 `else` 的结构、给 `FirePrompt` 加状态。三个 `return` 覆盖了全部已知的独立请求，改动最小、易验证（评审 W1 的建议方向，作者选择更小的一种）
- **逐分支的归属**（评审 W1 逐个核对）：

  | 分支 | 失败意味着轮次结束？ | 处理 |
  |---|---|---|
  | `else`（prompt、降级成 prompt 的转向、主动 new） | prompt **是** | 保留 `BusyClear()` |
  | `id_steer` | 否 | 已有 `return` |
  | `id_set_mode` / `id_load` / `id_list` | 否 | **加 `return`** |
  | `id_initialize` / 握手 `id_session_new` | 否 | 握手期 `session_id == ''`，`EnsureReady()` 挡住所有 prompt，busy 恒假——不动 |

- **主动 `session/new` 落 `else`**：它的失败会清 busy，但 `NewSession()` 有 busy 守卫，轮次中到不了——不动
- **`id_load` 的 `return` 放在既有清理之后**：那个分支已经调了 `EndReplaySuppression()`（上一版加的）并做失效条目处理，`return` 加在它们之后
- **模式变量无需回滚**（评审 N1）：`cur_mode` 只在成功分支改写；`last_set_mode` 每次 `SetMode` 覆盖
- **与取消的交互**（评审 N1）：`BusyClear()` 内含 `ClearCancelling()`——修前「取消等待中模式被拒」会误清 `cancelling`；修后退出路径完整（stopReason / prompt error / `CancelTimeout` / `Stop`），无悬挂

### D2（B）：`ContextChanged` 同步两个行号锚

```vim
# 原地替换分支（start > 0）末尾，FollowTail 之前
var delta = len(rows) - old_h
if stream_lnum > 0 && stream_lnum >= start + old_h
  stream_lnum += delta
endif
for [tid, tlnum] in items(tool_blocks)
  if tlnum >= start + old_h
    tool_blocks[tid] = tlnum + delta
  endif
endfor
```

- **条件拆解**：
  - `stream_lnum > 0`：流式块开着。没开时 `stream_lnum == 0`，不能动
  - `>= start + old_h`：锚在旧 `[CTX]` 块**末行之下**（`start` 是块首行、`old_h` 是块高）。等于即紧贴块下方
  - `delta = len(rows) - old_h`：新块高减旧块高。变矮为负、变高为正、清空为 `-old_h`
- **`stream_lnum` 指的是流式块的「当前末行」**（评审 N2 更正：`StreamChunk` 遇换行会递增它，不是首行）。用它判断仍然充要：`LogLines` 恒插在 `input_lnum - 1`（严于流式块之下），`StreamChunk` 的续行插在 `stream_lnum` 后并顺推下方的 `[CTX]`——两者永不交错，所以「流式块整体」要么全在 `[CTX]` 之上、要么全在之下
- **`tool_blocks` 要遍历**：它是 `dict<number>`（toolCallId → 摘要行号），一次 `ContextChanged` 可能有多个工具块在块下方，各自平移
- **为什么这个条件能区分情形 1-3、6 与 4-5**：情形 4（`Log` 在下方插）根本不进原地替换分支；情形 5（`[CTX]` 在流式块下方）锚 `< start + old_h`，条件不成立
- **`old_h == 0` 不可达**（评审 N2）：`start > 0` 时 `CtxBlockHeight()` 恒 `>= 1`
- **放在 `appendbufline` 之后**：`delta` 依赖 `len(rows)`，而 `rows` 在此之前已算好
- **已验证**：情形 1-5 打补丁后全部「完好=1 / 写对=是」，情形 4、5 没被改坏；情形 6 的三项断言（摘要行已更新 / 旧 pending 行消失 / 附件条目还在）全部翻正

### D3：A 的测试怎么造「轮次进行中、独立请求失败」

A 的既有测试（`t/test_protocol_session.vim` 的 `AgentMode reject_me`）只在**空闲态**测——所以一直没发现。要测的是「轮次进行中」：

```
SendPromptText → 等 PendingPerm() > 0（轮次挂起）
→ AgentMode reject_me / 直调 LoadEntry(expired)
→ 断言 IsBusy() 仍为 true、PendingPerm() 仍 > 0
```

- **load error 的那条要直调底层 `LoadEntry`**：命令层的 `:AgentSessionLoad` 有 busy 守卫，轮次中发不出去。直调是为了模拟「load 更早发出、它的 error 在轮次期间才到」这个真实时序——**测试注释里要写明这是绕过守卫的构造**，免得后人以为命令层能发
- **「busy 守卫恢复」这一环用 `:AgentSessionLoad 1`（有参）**（评审 W3）：无参的 `LoadLatest()` 会从登记表取最近一条——那是握手会话的 sid，mock 对它回 `-32602`，`SessionId()` 也不变。突变验证（去掉 `return`）时那一半断言会**空真**。先 `AgentSessionList` 再 `:AgentSessionLoad 1`，突变时守卫被绕过 → load 成功 → sid 变化 → 两边都红
- **权限等待用 `PendingPerm() > 0`**，不用文本锚（上一轮的残留行会误命中）
- 收尾：答复那个权限请求，让轮次正常结束

### D4：B 的测试用 Dispatch 直喂，`Dispatch` 要包 `try/catch`

和 `t/test_stream_newlines.vim` 同一模式——不走 mock 的流式夹具，直接喂 update。每步后检查：

- `SepIntact()`：分隔线恰一条、原样、其下无非空
- 「后续 chunk 写在流式块内」：流式块首行特征（`S?-open`）与后续特征（`T?`）**出现在同一行**
- 工具块：`tool_call_update` 之后，摘要行已更新为 `completed`、旧的 `pending` 行消失、`[CTX]` 的条目行还在

**`Dispatch` 的封装必须包 `try/catch`**（评审 W4）：修前的情形 3（清空）会让 `stream_lnum` 越过文件尾，`getbufline(b, stream_lnum, stream_lnum)[0]` 抛 `E684`。生产路径有 `OnLine` 的 `try/catch` 兜着（表现为 `T3` 静默丢失），但测试脚本里不包的话，异常会中止脚本、跳过后面的对照情形——**突变验证时会误以为对照也红了**。

五个情形 + 工具块各一组，**含两个对照**（情形 4、5）：对照用来证明修法没有过度修正。

## Risks / Trade-offs

- **B 的修法假设「同时只有一个流式块」**：`stream_lnum` 是单值。当前实现就是单流式块，成立。若日后做并行多会话（多个流式块），这段要跟着改成按会话查表
- **`tool_blocks` 的值都是块首行**：`tool_blocks[id] = input_lnum - len(rows)`，工具块可能跨多行（折叠体），但摘要行始终是块首行——条件用它判断够
- **`CtxBlockLnum()` 找不到块时 `start == 0`**：走 `LogLines` 新建分支，不进原地替换，本修法不触发——安全
- **A 只覆盖「已知的」独立请求**：日后再加新的独立请求（比如 set_model），其错误分支也要记得 `return`。`else` 分支保留 `BusyClear()` 是为了 prompt——新请求若落 `else` 会重蹈覆辙。这是「加三个 return」相比「重构 else」让出的那一寸
- **两个缺陷的起始版本未核实**：不在本次范围，发版时按「`git show` 输出先落变量、判非空再数」的规矩逐版本核对
