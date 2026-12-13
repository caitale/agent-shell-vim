## MODIFIED Requirements

### Requirement: 本地会话登记与跨启动恢复

插件将成功的会话（新建/加载/正常握手）登记到本地（preset、sessionId、标题、目录、时间），持久化存储。登记表按工作目录隔离：每个条目归属于该会话的原始目录；写入时只替换该目录的条目，其他目录的条目原样保留——多个 Vim 并发使用时互不覆盖；没有目录信息的条目对所有目录可见。`:AgentSessionLoad` 无参数时取**当前工作目录**最近登记的一条：若 agent 未运行则按登记的 preset 自动启动后加载。登记表条目失效（load 失败）时提示并可从登记表清除该条目。

#### Scenario: 登记持久化

- **WHEN** 会话建立成功后退出 Vim 再进入
- **THEN** 登记表仍含该会话条目

#### Scenario: 无参恢复含自动启动

- **WHEN** agent 未运行，执行 `:AgentSessionLoad`（当前目录有登记的会话）
- **THEN** 按登记 preset 自动启动 agent 并 load 当前目录最近的会话

#### Scenario: 无参恢复只取当前目录

- **WHEN** 登记表里有其他工作目录的会话、且它比当前目录的任何会话都更近使用，执行 `:AgentSessionLoad`（无参数）
- **THEN** 恢复的是当前目录最近的那条，不是其他目录的

#### Scenario: 多个 Vim 并发互不覆盖

- **WHEN** 两个 Vim 分别在不同工作目录使用 agent-shell-vim，各自登记会话（共用同一份登记表）
- **THEN** 任一方写入后，另一方的条目仍在登记表里；各自的无参恢复取到的是自己目录的会话

#### Scenario: 失效条目降级

- **WHEN** 无参 load 的目标会话已失效（agent 返回错误）
- **THEN** 提示失效并从登记表清除该条目，不自动尝试下一条

#### Scenario: 空登记表提示

- **WHEN** 执行 `:AgentSessionLoad`（无参数）且当前目录没有登记的会话
- **THEN** 提示无可恢复会话并引导使用 `:AgentSessionList`，不启动 agent、不发送 RPC；提示区分两种情况——登记表完全没有条目，还是只有其他工作目录的条目

#### Scenario: 自动启动失败

- **WHEN** 无参 load 触发自动启动，但登记的 preset 已不存在（或 agent 启动失败）
- **THEN** 错误呈现、不发送 session/load，提示可清除该登记条目
