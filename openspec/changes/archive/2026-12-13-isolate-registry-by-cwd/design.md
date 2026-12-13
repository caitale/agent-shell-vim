# Design: isolate-registry-by-cwd

> 第二稿。初稿被评审推翻 5 个 Blocking（B1–B5），核心问题是「内存副本 + 写时合并」的结构：内存只装「我的目录 + 公共区」，但 `Register` 可以带任何 cwd（在 X 恢复 Y 的会话）→ 那条记录三个桶都不属于，写盘时被丢。第二稿改为**无内存副本：唯一的写入口 `WriteRegistry(Mutate)` 把完整列表交给变换函数——读盘 → 变换 → 写回；读也直接读盘。内存里不留任何登记表状态**

## Context

`sessions.vim` 的登记表：

```vim
var registry: list<dict<any>> = []      # 条目 {preset, sessionId, title, cwd, lastUsed}
var registry_loaded = false
const REG_CAP = 20

LoadRegistry()   # registry_loaded 置位后不再读文件
SaveRegistry()   # writefile 整份覆盖
Register(preset, sessionId, title, cwd = '')   # 去重键 = sessionId；insert 到 [0]；cap 20
Latest()         # registry[0]
RemoveEntry(sessionId)
Registry()       # 只有测试在用
```

调用点（**`LoadRegistry()` 的全部调用者**——初稿漏列了前两个，误导性很强）：

| 调用者 | 位置 |
|---|---|
| `Register()` 开头 | `sessions.vim` |
| `RemoveEntry()` 开头 | `sessions.vim` |
| `Latest()` → `LoadLatest()`（无参恢复） | `sessions.vim` |
| `Registry()`（仅测试） | `sessions.vim` |
| 自动启动链 | 经 `sessions.LoadLatest()`（`session.vim` 的 `StartWithPendingLoad` 持有它取出的 entry） |

`Register` 的三处调用：握手成功（`getcwd()`）、主动 new（`getcwd()`）、load 成功（**条目的 cwd**）。

**夹具里的 cwd 并不是「同 cwd」**（评审 B3）：测试进程的 cwd 是仓库根（`run.sh` 开头 `cd` 到仓库根），而 mock 的 `session/list` 条目和两个测试文件里十几处硬编码 `'/tmp'`。按目录过滤后这些断言会红——是语义变更，见 D7。

## Goals / Non-Goals

**Goals**：多个 Vim 并发写登记表互不覆盖；无参恢复取当前目录的最近一条；旧格式登记表能读；跨目录恢复的登记不丢。

**Non-Goals**：原子写 / 文件锁；同一个会话被两个 Vim 同时打开的互斥；`session/list` 结果落盘。

## Decisions

### D1：归属键 `CwdKey()`——空返回空、根目录保留、去尾斜杠

```vim
def CwdKey(cwd: any): string
  if type(cwd) != v:t_string || cwd ==# ''
    return ''                       # → 公共区
  endif
  var p = fnamemodify(cwd, ':p')    # 展开成绝对路径
  return p ==# '/' ? '/' : substitute(p, '/\+$', '', '')
enddef
```

实测（2026-12-13）：

| 输入 | `fnamemodify(x, ':p')` | 备注 |
|---|---|---|
| `''` | **当前目录** | 所以必须先判空，不能让空串走到 `:p` |
| `'/tmp/x'` | `/tmp/x` | **不统一尾斜杠**——要自己 `substitute` |
| `'/tmp/x/'` | `/tmp/x/` | 同上 |
| `'/'` | `/` | `substitute` 后变空 → **必须特判**（评审 B5） |
| `'/tmp/x/../y'`、`'/tmp//x'` | 原样 | 不化简；`getcwd()` 不会产生这两种写法 |

- **`type()` 保护**：登记表是 JSON，手工编辑可能写出 `"cwd": null`——vim9 下 `v:null` 赋给 string 形参会炸 E1013
- **不解析符号链接**：macOS 的 `/tmp` 是 `/private/tmp` 的链接。`getcwd()` 在 `/tmp` 下返回 `/private/tmp`，所以**两个 Vim 都用 `getcwd()` 时天然一致**。测试里手工写登记表时，cwd 要用 `resolve()` 或 `getcwd()`，不能硬写 `/tmp/...`（评审 W2）
- **写盘存规范化后的键**：磁盘上的条目自己就是规范的

### D2：无内存副本——唯一的写入口把「完整列表」交给变换函数

```vim
# 唯一的写入口：读盘一次 → Mutate 改它想改的 → 写回一次
def WriteRegistry(Mutate: func(list<dict<any>>): list<dict<any>>)
  var path = RegPath()
  writefile([json_encode(Mutate(ReadRegistryFile(path)))], path)
enddef

# 「只动 target 这一桶」的拆分——只有 Register 用（RemoveEntry 按 sessionId 跨桶删）
# 返回 [bucket, rest]：bucket = 属于 target 的条目；rest = 其余条目，原样
def Split(on_disk: list<dict<any>>, target: string): list<list<dict<any>>>
  return [
    filter(copy(on_disk), (_, e) => CwdKey(e->get('cwd', '')) ==# target),
    filter(copy(on_disk), (_, e) => CwdKey(e->get('cwd', '')) !=# target),
  ]
enddef
```

**三类条目：**

| 类别 | 判据（`k = CwdKey(e.cwd)`） | 谁能看到（读） | 谁会改它（写） |
|---|---|---|---|
| 目录 D | `k != ''` | D 下的 Vim | `target == k` 的写 |
| 公共区 | `k == ''` | 所有 Vim | 所有 Vim |

- **没有「内存副本」**。`Register` / `RemoveEntry` 各调一次 `WriteRegistry`，读一次、写一次。`Latest()` / `Registry()` 每次直接读盘。初稿的 `registry`（内存）和 `registry_loaded`（缓存标志）**都删掉**——缓存标志正是 bug 的根源
- **`target` 是「要改的那个桶的键」，不是「我的目录」**。`Register(…, cwd = Y)` 时 `target = CwdKey(Y)`——在 X 的 Vim 里恢复 Y 的会话，改的是 Y 那一桶。条目永远落在它 cwd 对应的桶里。**这是评审 B1 的修法**：初稿的内存只装「我的目录 + 公共区」，带 Y 的条目三个桶都不属于，写盘时被丢
- **`rest` 原样写回**：别的目录的条目一个字节都不动。这是「不覆盖」的保证
- **每次都重读磁盘**：`on_disk` 永远是新鲜的。「同目录开两个 Vim」后写的能看到先写的；被另一个 Vim 删掉的条目不会在本进程的下一次写里「复活」——根本没有内存副本可陈旧

### D3：三个写操作

```vim
export def Register(preset: string, sessionId: string, title: string, cwd: any = '')
  var target = CwdKey(cwd)
  WriteRegistry((on_disk: list<dict<any>>): list<dict<any>> => {
    var [bucket, rest] = Split(on_disk, target)
    # 去重：只在目标桶内按 sessionId（碰不到别的目录的同一 sessionId）
    var kept = filter(copy(bucket), (_, e) => e->get('sessionId', '') !=# sessionId)
    insert(kept, {preset: preset, sessionId: sessionId, title: title,
                  cwd: target, lastUsed: strftime('%Y-%m-%dT%H:%M:%S')}, 0)
    if target !=# ''
      # 目录桶：cap 裁掉桶尾最旧的
      kept = slice(kept, 0, REG_CAP)
      # 迁移：条目进了目录桶之后，公共区里同 sessionId 的旧条目要删掉（D4）
      rest = filter(rest, (_, e) => !(CwdKey(e->get('cwd', '')) ==# ''
                                      && e->get('sessionId', '') ==# sessionId))
    endif
    # 公共区（target == ''）不 cap：它是旧格式的遗留，只会随使用迁出、不会增长
    return kept + rest
  })
enddef

export def RemoveEntry(sessionId: string)
  # 按 sessionId 跨桶删：清理的是「这个会话失效了」，对所有目录都失效
  WriteRegistry((on_disk: list<dict<any>>): list<dict<any>> => {
    var kept = filter(copy(on_disk), (_, e) => e->get('sessionId', '') !=# sessionId)
    # 有变化才写（保留现有的判断）：空操作不写盘，文件损坏时也不会被空表覆写
    return len(kept) < len(on_disk) ? kept : on_disk
  })
enddef
```

- **去重只在桶内**：`filter` 作用在 `bucket` 上。**不变量是「桶内唯一」，不是「全局唯一」**——同一个 `sessionId` 可以同时出现在两个目录桶里（比如先在 `/tmp` 桶留下一条，之后又在仓库根登记了同一条）。这是允许的：两个目录各自恢复同一条会话是合法的。`RemoveEntry` 按 `sessionId` **跨桶**删——它清理的是「这个会话失效了」，对所有目录都失效
- **cap 只裁目录桶，在拼回 `rest` 之前**：裁掉的是桶尾最旧的（vim9 的 `filter()` 保序、头插在前）。从「全局 20」变成「每目录 20」——两个项目各聊各的，不会互相挤掉
- **公共区的迁移在一次写里完成**：新条目进了目录桶，同一次写的 `rest` 里把公共区的旧条目删掉。这正是 `Mutate` 要看到**完整列表**而不是只看目标桶的原因
- **`Register` 里现有的 `slice(registry, 0, REG_CAP)` 要删**：它裁的是整份内存，会把公共区一起裁掉（评审 B1 的连带）
- **lambda 的类型标注**：`func(list<dict<any>>): list<dict<any>>`。备忘里的规矩——lambda 体内直接调 import 的函数会炸 E1013，这里 `Split` / `CwdKey` 都是**本脚本**的 def，不是 import 来的，安全

### D4：load 成功后重登记的 cwd

`HandleLoadResult`：条目的 cwd **非空时用条目的，为空时用 `getcwd()`**。

- 现在的 `loading_entry->get('cwd', getcwd())` 对「键存在但为空串」返回空串——条目会永远留在公共区。要改成显式判空
- **语义**：cwd 是会话的原始目录。在 X 恢复了 Y 的会话，它仍属于 Y——在 X 里无参恢复，不会恢复到它
- **公共区条目在哪个目录被恢复，从此属于那个目录**

### D5：读 = 从磁盘取「我的目录 + 公共区」，**我的目录在前**

```vim
export def Latest(): dict<any>
  var on_disk = ReadRegistryFile(RegPath())
  var mine_key = CwdKey(getcwd())
  var mine   = filter(copy(on_disk), (_, e) => CwdKey(e->get('cwd', '')) ==# mine_key && mine_key !=# '')
  var shared = filter(copy(on_disk), (_, e) => CwdKey(e->get('cwd', '')) ==# '')
  return empty(mine) ? (empty(shared) ? {} : copy(shared[0])) : copy(mine[0])
enddef
```

- **不按 `lastUsed` 排序**，靠头插 + `filter()` 保序（vim9 的 `filter()` 保持原顺序）。桶内的顺序就是最近使用在前
- **`mine` 永远优先于 `shared`**（评审 B2）：初稿写盘顺序是 `mine + shared + others`，X 写盘后磁盘变成 `[X1, S_shared, Y1]`——公共区跑到 Y 的前面了。Y 读入时若简单 `filter(Y || '')` 会得到 `[S_shared, Y1]`，`Latest()` 返回公共区的旧条目而不是 Y 自己的。**现在读的时候显式分两步**，不依赖磁盘上的顺序
- **`Registry()`**（仅测试）：返回 `mine + shared`，与 `Latest()` 用同一个过滤——这样既有断言 `sess_registry_has_known` 的语义是「我能看到的条目里有它」
- **磁盘上的顺序不重要**：写盘是 `Mutate(on_disk)` 的输出，`Register` 的 `Mutate` 拼成 `bucket + rest`。顺序只是给人读的，读入端从不依赖它

### D6：损坏文件「警告一次」靠 `corrupt_warned_path`

- 初稿去掉 `registry_loaded` 后，每次读都会重打「登记表读取失败」——原实现是靠「只读一次」做到「只警告一次」的（评审 B4）
- **`var corrupt_warned_path = ''`**：`ReadRegistryFile` 遇到解析失败时，若 `path !=# corrupt_warned_path` 才打日志并记下；成功解析时清空它；`ResetForTest()` 也清空
- **文案去掉「已重置」**：读路径不再覆写文件，说「已重置」是假的。改成「登记表读取失败（文件保持原样）」
- **读路径不覆写损坏文件**：另一个 Vim 可能正在写到一半，这时把文件当损坏、用空表覆写会把全表清空。损坏的文件保持原样，等下一次成功的写
- **`registry_corrupt_reset` 断言要改**：评审发现它原来是**空真**——测试先写损坏 JSON、再调旧 `ResetForTest()`（置 `registry_loaded = true`），于是从没读过损坏文件，它匹配的「登记表为空」是更早的一条日志。改为断言「登记表读取失败」出现且仅出现 1 次

### D7：夹具里的 `'/tmp'` 是语义变更，不是回归

测试进程的 cwd 是仓库根，夹具里硬编码 `/tmp` 的地方按目录过滤后会红。**逐处判断怎么改**：

| 夹具 / 断言 | 现状 | 怎么改 |
|---|---|---|
| mock 的 `session/list` 条目 `cwd: "/tmp"` | 列表里的条目属于 `/tmp` | **保持**。带参 `:AgentSessionLoad 1` 走的是 `session/list` 的条目，不经过登记表过滤，load 仍能成功；load 成功后以条目的 cwd（`/tmp`）重登记——落在 `/tmp` 桶里 |
| `sess_registry_has_known`（`Registry()` 里有 known） | 恢复后 known 的 cwd 是 `/tmp`，不在「我的目录」 | **这是真语义变更**：`Registry()` 现在只返回我能看到的。改为直接读文件断言（文件里有 known），或改断言名为「当前目录可见的条目里没有 /tmp 的」 |
| `sess_registry_file`（文件含 known） | — | 不受影响 |
| `sess_auto_start_chain`（`Register(…, '/tmp')` 后无参恢复） | 登记在 `/tmp` 桶，当前目录是仓库根 → 无参恢复找不到 | **夹具改传 `getcwd()`**。它测的是「无参恢复触发自动启动」，cwd 是什么无关紧要 |
| `sess_preset_missing` | 同上 | 同上 |
| `test_session_switch.vim` 的 `autoload` case | 同上（初稿的 tasks 漏了这个文件） | 同上 |
| `sess_empty_registry_hint` | 只调 `ResetForTest()`，文件里还有前面写过的条目；旧代码靠 `registry_loaded = true` 跳过读盘 | **测试要显式清空文件**。`ResetForTest()` 只清内存与告警标记，不删文件（否则 `registry_corrupt_reset` 刚写的损坏夹具会被删掉） |
| `replay_registry_clean` | 回放跳过了客户端的 `session/new` 请求，响应（id+1000 重映射后）走主动 new 的形状判别分支，以 `getcwd()` 登记 | 不受影响（评审核实） |
| 其余 19 个测试文件 | 只调 `ResetForTest()`，不删文件 | 每个文件的登记表路径各不相同，但**两连跑的第二轮会读到上一轮残留**。`run.sh` 开头统一清这些文件 |

### D8：测试——单进程为主，双进程只留一个精简 E2E

- **单进程能覆盖绝大部分场景**。bug 的两个本质——「写时看不到别人的条目」和「读时用陈旧副本」——在单进程里用「直接 `writefile` 模拟另一个 Vim 写了」就能复现：外部写 → 本进程 `Register` → 断言外部写的条目还在
- **突变①（恢复「读一次就缓存」）在异目录场景下抓不到**（评审 W2）：写路径直接读盘拼 `rest`，不经过读路径。要钉住它，得测「他进程写后，本进程的 `Latest()` / `Registry()` 能感知」——`registry_rereads_each_time` 就是这条
- **双进程 E2E 保留一个**：`job_start` 起第二个 Vim。评审实测可行，但有坑：
  - `-S` 必须传**绝对路径**——`job_start` 切到 `cwd` 之后，相对路径找不到脚本
  - 子进程的 cwd 用 `job_start(cmd, {'cwd': …})` 指定
  - 子进程**不要死等**父进程的信号（挂起风险）：登记完写信号文件就退出；父进程轮询信号文件，**必加超时**
  - macOS 下子进程的 `getcwd()` 返回 `/private/tmp/...`——断言时用 `resolve()` 或 `getcwd()`，不能硬写 `/tmp/...`

## Risks / Trade-offs

- **读-改-写非原子**：两个 Vim 在同一瞬间写，仍可能互相覆盖。窗口从「每次写必覆盖」缩到「同一瞬间」。Vim 没有可移植的文件锁，不做
- **每次读都访问磁盘**：`Latest()`（无参恢复，用户操作）、`Registry()`（测试）。频率极低，无性能问题。**状态栏之类的高频路径不要调它们**
- **「不可写时降级为内存登记」的既有行为**（`SaveRegistry` 的 `catch`）：无内存副本后，写失败就是写失败——下一次读不会看到这次的登记。如实降级：打一次 `[SESS]` 提示，不再静默
- **符号链接两侧算两个目录**：见 D1。接受
- **无参恢复的行为变了**：跨目录恢复过的用户可能一时找不到之前的会话——`:AgentSessionList` 列的是 agent 的全部会话，能找到。发版说明里要写
- **LRU cap 变成「每目录 20」**：文件可能变大，忽略
