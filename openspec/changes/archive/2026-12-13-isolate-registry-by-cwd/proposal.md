# Proposal: isolate-registry-by-cwd

## Why

多个 Vim 同时用 agent-shell-vim（比如几个终端各开一个，分别在几个项目里）时，会话登记表互相覆盖，无参恢复也会恢复错。

### 复现（2026-12-13，两个 Vim 进程 + mock agent 实测）

```
[1] Vim A（目录 X）启动并登记会话 A     → sessions.json 1 条
[2] Vim B（目录 Y）启动，读到 A，登记 B  → sessions.json 2 条
[3] Vim A 新建一个会话，再登记一次       → A 用的是自己内存里的旧表（1 条，不知道 B 的存在）
[4] A 整份覆盖写盘                       → sessions.json 2 条

最终文件里：A 的两个会话。B 的会话出现次数 = 0 —— 被抹掉了。
```

### 根因

`sessions.vim` 的登记表：

- `LoadRegistry()` 只在**进程生命周期内读一次文件**（`registry_loaded` 置位后不再读），之后一直用内存里的那份
- `SaveRegistry()` 每次都**整份覆盖**
- 没有并发保护，也没有「这条是谁的」的概念

两个 Vim 各自持有独立的内存副本，谁后写谁覆盖。

### 连带问题：无参恢复取的是「全局最近一条」

`:AgentSessionLoad`（无参）恢复 `registry[0]`——所有 Vim、所有目录里最近登记的那一条。两个 Vim 并用时，在项目 X 的 Vim 里按无参恢复，可能恢复成项目 Y 的会话，agent 拿着 Y 的上下文回答 X 的问题。

## What Changes

- **登记表按工作目录隔离**：每条登记的 `cwd` 字段（已有）就是它的归属。读写都按「当前 Vim 的工作目录」过滤
- **写改为读-改-写**：每次写盘前重新读文件，只替换 / 插入**目标目录**的条目（在 X 恢复了 Y 的会话，改的是 Y 那一桶），其余目录的条目原样保留
- **无参恢复取「当前目录的最近一条」**，不再取全局最近一条
- **旧格式兼容**：没有 `cwd` 字段或 `cwd` 为空的条目归入公共区——任何目录的 Vim 都能看到、都不会被别的 Vim 的写抹掉

## Non-Goals

- **原子写 / 文件锁**：读-改-写不是一个原子操作，两个 Vim 在同一瞬间写仍有极小的窗口互相覆盖。Vim 没有可移植的文件锁，本 change 不引入。窗口从「每次写必覆盖」缩到「同一瞬间才可能」，如实记为已知边界
- **同一个会话被两个 Vim 同时打开**：插件不拦。这是 agent 侧的一致性问题，不是登记表的问题
- **把 `session/list` 的结果落盘**（即「`session_list.json`」）：不需要——完整的会话列表一直在 agent 那边，`:AgentSessionList` 现问现列，本来就是全局的
- **按进程 id 隔离**：重启后的 Vim 是新进程，按 pid 隔离会让重启后找不到自己上次的会话。用户已选按目录

## Capabilities

**Modified**：
- `session-management`——「本地会话登记与跨启动恢复」：正文补「登记表按工作目录隔离；无参恢复取当前目录的最近一条」；新增「多 Vim 并发互不覆盖」「只恢复当前目录的会话」两个场景（原有 5 个保留）

## Impact

- **代码**：`sessions.vim` **结构性重写**——删掉内存副本（`registry` / `registry_loaded` / `LoadRegistry` / `SaveRegistry`），改为「唯一的写入口 `WriteRegistry(Mutate)`：读盘 → 变换 → 写回」；`Register` / `RemoveEntry` / `Latest` / `Registry()` 都直接读盘。`session.vim` 的 `HandleLoadResult` 重登记时 cwd 为空回退 `getcwd()`
- **行为变更**：无参恢复的目标从「全局最近」变成「当前目录的最近」。在单个 Vim、固定目录下使用时**行为不变**；曾经跨目录恢复过的用户可能感觉「上次那个会话不见了」——它还在登记表里，用 `:AgentSessionList` 能找到
- **测试**：既有夹具里的 cwd **不是**「同 cwd」——测试进程在仓库根，mock 的 `session/list` 条目和两个测试文件里十几处硬编码 `'/tmp'`（初稿误判为「预期不受影响」，评审 B3 纠正）。按目录过滤后 `sess_registry_has_known`、`sess_auto_start_chain`、`sess_preset_missing`、`test_session_switch` 的 `autoload_*`、`sess_empty_registry_hint`、`registry_corrupt_reset` 会红——逐处判断是语义变更还是回归（见 tasks 第 2 节），**不许直接改断言**。`replay_registry_clean` 不受影响（回放以 `getcwd()` 登记）。新增单进程测试覆盖并发矩阵，另留一个双 Vim 进程的 E2E
- **发版**：不在本次范围。行为变更（无参恢复的目标变了）→ 发版时按 minor
