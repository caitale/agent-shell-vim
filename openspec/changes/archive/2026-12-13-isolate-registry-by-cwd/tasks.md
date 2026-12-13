# Tasks: isolate-registry-by-cwd

## 1. `sessions.vim`：无内存副本，写 = 读盘 → 变换 → 写回

- [x] 1.1 新增 `def CwdKey(cwd: any): string`：非 string 或空 → `''`；否则 `p = fnamemodify(cwd, ':p')`，`p ==# '/' ? '/' : substitute(p, '/\+$', '', '')`。**三个实测坑**：`:p` 对空串返回当前目录（所以先判空）、不统一尾斜杠（所以要 substitute）、`'/'` 会被 substitute 成空（所以特判）
- [x] 1.2 新增 `def ReadRegistryFile(path: string): list<dict<any>>`：文件不存在 → `[]`；解析成功 → 列表并清空 `corrupt_warned_path`；解析失败 → `[]`，且仅当 `path !=# corrupt_warned_path` 时打一次「登记表读取失败（文件保持原样）」并记下该路径。**读路径不覆写损坏文件**（另一个 Vim 可能正在写）。**`return parsed` 必须在 `try` 内**（复审 N1 实测：文件内容是 `[123]` 这种非 dict 数组时，`return parsed` 在返回类型检查处抛 E1012——放在 `try` 外就逃出 `catch`）。只接受 `type(parsed) == v:t_list`，且每个元素是 dict（不是的元素丢掉）
- [x] 1.3 新增 `def WriteRegistry(Mutate: func(list<dict<any>>): list<dict<any>>)`：`writefile([json_encode(Mutate(ReadRegistryFile(path)))], path)`。`mkdir` 的既有处理保留；写失败（不可写）→ 打一次 `[SESS]` 提示，不再静默
- [x] 1.4 新增 `def Split(on_disk: list<dict<any>>, target: string): list<list<dict<any>>>`：返回 `[bucket, rest]`，`bucket` = `CwdKey(e.cwd) == target` 的条目。**返回类型写精确的嵌套 list**（复审 N1：写 `list<any>` 会让解构出来的 `bucket` / `rest` 退化成 `any`）。只有 `Register` 用它
- [x] 1.5 **删掉** `var registry` / `var registry_loaded` / `LoadRegistry()` / `SaveRegistry()`
- [x] 1.6 `Register(preset, sessionId, title, cwd: any = '')`：按 design D3——`WriteRegistry` 内 `Split` → 桶内按 `sessionId` 去重 → 头插（`cwd` 存 `CwdKey()` 的结果）→ 目录桶裁 `REG_CAP` 并从 `rest` 里删掉公共区同 `sessionId` 的旧条目 → `kept + rest`。**删掉现有的 `slice(registry, 0, REG_CAP)`**（它裁整份，会把公共区裁掉）。**去重只在桶内**（同一个 `sessionId` 可以同时出现在两个目录桶里，允许）
- [x] 1.7 `RemoveEntry(sessionId)`：`WriteRegistry` 内按 `sessionId` **跨桶**过滤（不变量是「桶内唯一」不是全局唯一；清理的是「这个会话失效了」，对所有目录都失效）。**保留现有的「有变化才写」**：没匹配到就不写盘（复审 N2）
- [x] 1.8 `Latest()`：直接读盘（design D5）——`mine` = 当前目录的、`shared` = 公共区的，**`mine` 优先**；返回 `mine[0]`，没有则 `shared[0]`，都没有 → `{}`
- [x] 1.9 `Registry()`：读盘，返回 `mine + shared`（与 `Latest()` 同一过滤）
- [x] 1.10 `LoadLatest()` 的空提示：`Latest()` 为空时，读一次盘判断——磁盘上**完全没有条目** → 「登记表为空」；磁盘上有别的目录的条目 → 「当前目录没有登记的会话」。两种都引导 `:AgentSessionList`、不启动 agent、不发 RPC
- [x] 1.11 `ResetForTest()`：**只清内存里的 `corrupt_warned_path`**，不删、不写任何文件（它现在没有别的内存状态可清）。各测试文件的登记表文件由 `run.sh` 开头统一清
- [x] 1.12 `session.vim` `HandleLoadResult` 的重登记：`cwd` 为空时回退 `getcwd()`（现在 `loading_entry->get('cwd', getcwd())` 对「键存在但为空串」返回空串），并对 `cwd` 做 `type() == v:t_string` 保护（JSON `null` 会炸 E1013）

## 2. 既有夹具的 `/tmp`——语义变更，逐处处理（design D7）

- [x] 2.1 `t/test_protocol_session.vim`：
  - `sess_registry_has_known`（约 459-467 行）：`Registry()` 现在只返回当前目录可见的。恢复后 known 的 cwd 是 `/tmp`，不在其中。**改为直接读登记表文件**断言文件里有 `sess_mock_known`（证明「登记持久化」）；并新增一条 `sess_registry_scoped_to_cwd`：`Registry()` 里**没有** cwd 为 `/tmp` 的条目
  - `sess_registry_file`：不变
  - `sess_auto_start_chain`（约 473 行）、`sess_preset_missing`（约 491 行）：`Register(…, '/tmp')` → **改传 `getcwd()`**。它们测的是「无参恢复触发自动启动」，cwd 是什么无关紧要
  - `sess_empty_registry_hint`（约 374-379 行）：**测试里显式清空登记表文件**（`writefile(['[]'], path)`）后再测——旧代码靠 `registry_loaded = true` 跳过读盘，现在每次都读
  - `registry_corrupt_reset`（约 772-779 行）：评审发现它是**空真**（旧 `ResetForTest()` 置 `registry_loaded = true` 后从没读过损坏文件）。改为断言「登记表读取失败」**恰出现 1 次**，且损坏文件**未被覆写**（读路径不动它）
- [x] 2.2 `t/test_session_switch.vim` 的 `autoload` case（约 219 行）：`Register(…, '/tmp')` → 改传 `getcwd()`
- [x] 2.3 mock 的 `session/list` 条目 `cwd: "/tmp"`：**保持**。带参 load 走 `session/list` 的条目，不经过登记表过滤，load 仍成功；重登记落在 `/tmp` 桶
- [x] 2.4 `t/run.sh` 开头：统一清各测试的登记表文件（两连跑的第二轮会读到上一轮残留）。现有的命名有规律，一行通配即可（复审 N3）：`rm -f /tmp/as_*_reg.json /tmp/agent_shell_*reg*.json`

## 3. 新测试

- [x] 3.1 新文件 `t/test_registry_cwd.vim`（**单进程**；「另一个 Vim 写了」用直接 `writefile` 模拟；手工写登记表时 cwd 用 `resolve()` 或 `getcwd()`，macOS 的 `/tmp` 是 `/private/tmp` 的链接）：
  - `cwdkey_normalizes`：`CwdKey('/tmp/x')` == `CwdKey('/tmp/x/')`；`CwdKey('')` == `''`；`CwdKey('/')` == `'/'`；`CwdKey(v:null)` == `''`
  - `registry_latest_prefers_own_cwd`：文件里目录 Y 的条目比 X 的更近，在 X 下 `Latest()` 返回 X 的
  - `registry_latest_falls_back_to_shared`：X 没有自己的条目、公共区有一条 → `Latest()` 返回公共区的
  - `registry_latest_shared_not_ahead_of_own`：文件顺序是 `[shared, X1]`（模拟别的 Vim 写盘后的顺序）→ `Latest()` 仍返回 X1（钉住评审 B2）
  - `registry_save_keeps_other_dirs`：文件里有 Y 的条目 → 在 X 下 `Register` → 文件里 Y 的原样在
  - `registry_save_keeps_shared`：公共区的条目也原样在
  - `registry_cap_per_cwd`：X 下登记 25 条 → X 的剩 20 条（最旧的被裁），Y 的条目数不变
  - `registry_cross_cwd_register_lands_in_its_bucket`：在 X 下 `Register(…, cwd=Y)` → 文件里这条的 cwd 是 Y；X 的条目数不变（钉住评审 B1）
  - `registry_shared_migrates_on_reregister`：公共区有 S；`Register(…, S, cwd=X)` → 文件里 S 只有一条、cwd 是 X（迁移在一次写里完成）
  - `registry_legacy_no_cwd_field`：条目没有 `cwd` 键 → 归公共区，`Latest()` 能取到、不报错
  - `registry_rereads_each_time`：`Register` 后手工改写文件（模拟另一个 Vim）→ `Registry()` 能读到改写后的内容（**钉住突变①**——恢复缓存标志时这条红）
  - `registry_remove_survives_external_write`：外部写进来一条 → 本进程 `RemoveEntry` 一条别的 → 外部那条还在
  - `registry_empty_vs_other_cwd_hint`：文件完全没有条目 → 提示含「登记表为空」；文件只有别的目录的 → 提示含「当前目录」
  - `registry_corrupt_warned_once`：写损坏 JSON → 读三次 → 「登记表读取失败」恰 1 次；文件内容未被改动
- [x] 3.2 **双进程 E2E**：`t/test_registry_concurrent.vim`，用 `job_start` 起第二个 Vim（design D8）：
  - 子进程脚本 `t/_registry_child.vim`（放 `t/` 里——从自身路径推仓库根）；`-S` 传**绝对路径**；`job_start(cmd, {'cwd': Y, 'in_io': 'null'})`；**用 `v:progpath` 起子进程**（复审 W2：本机同时有 Homebrew 的 9.2 和系统的 9.1，硬写 `'vim'` 可能版本不一致——`[v:progpath, '-Nu', 'NONE', '-n', '-es', '-S', l:script]`）
  - **起子进程之前先 `delete()` 信号文件和 E2E 用的登记表**（复审 W2：两连跑的第二轮会立即命中上一轮的残留信号文件）
  - 顺序：父进程（X）登记 → 起子进程（Y）登记 → 子进程写信号文件后**立即退出**（不死等）→ 父进程轮询信号文件（**带超时**）→ 父进程再登记一次 → 断言
  - `concurrent_y_survives_x_write`：文件里 Y 的 sessionId 恰 1 次
  - `concurrent_x_survives`：X 的两条也在
  - `concurrent_latest_scoped`：父进程 `Latest()` 是 X 的
  - `concurrent_child_done`：子进程在超时前写出了信号文件（**区分「超时」和「被覆盖」**——超时时 `job_stop`，这条红，后面的 `concurrent_y_survives_x_write` 不至于让人误判成覆盖）
- [x] 3.3 挂进 `t/run.sh`

## 4. 回归与对账

- [x] 4.1 全量 `./t/run.sh` **两连跑** + 按断言名对账（基线 367）。第 2 节改过的断言若红，判断是语义变更还是回归——**不许直接改断言**
- [x] 4.2 突变验证（在副本的 `t/` 目录里跑）：
  - ① 恢复「读一次就缓存」→ `registry_rereads_each_time` 红
  - ② `WriteRegistry` 改回「整份覆盖」（`Mutate` 只返回新条目）→ `registry_save_keeps_other_dirs`、`concurrent_y_survives_x_write` 红
  - ③ `Register` 里 `target` 改成恒为 `CwdKey(getcwd())` → `registry_cross_cwd_register_lands_in_its_bucket` 红
  - ④ `Latest()` 去掉「`mine` 优先」、改成磁盘顺序 → `registry_latest_shared_not_ahead_of_own` 红
  - ⑤ `CwdKey('/')` 的特判去掉 → `cwdkey_normalizes` 红

## 5. 评审、verify 与归档

- [x] 5.1 **复审**（初稿 5B/3W/3N 被推翻，第二稿是结构性重写——必须复审）
- [x] 5.2 verify 三维（tasks 声明的每条断言名都存在于结果文件）→ archive → 合并 spec delta（session-management MODIFIED）
- [x] 5.3 README：会话管理一节补「登记表按工作目录隔离；无参恢复取当前目录的最近一条」；Backlog 重新记入「并行多会话（搁置，待选路线）」
- [x] 5.4 提交 → push → CI 绿（按 headSha 核对 run）。**发版与否另问**（无参恢复的目标变了 → minor）
