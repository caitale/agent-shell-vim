# Design: fix-perm-option-id

## Context

现状（对照代码）：

```vim
" session.vim
var perm_id_pending = 0                       # 4 个清零点：Stop(293) / Cancel(371) / PermAnswer(618) / 轮次结束(896)
def HandlePermission(msg: dict<any>)
  perm_id_pending = msg['id']
  var opts = msg['params']->get('options', [])
  var names = opts->mapnew((_, o) => o->get('text', o->get('optionId', '?')))   # ← 只认 text
  render.Log('PERM', 'Agent 请求权限 → y 允许 / n 拒绝  [' .. names->join(' | ') .. ']')
enddef
export def PermAnswer(optionId: string)       # ← 调用方决定 optionId
  …  result: {outcome: {outcome: 'selected', optionId: optionId}}
enddef

" render.vim SetupWindow
nnoremap <buffer> y … PermAnswer('allow_once')   # ← 写死
nnoremap <buffer> n … PermAnswer('reject_once')  # ← 写死
" plugin
command! AgentPermAllow call session.PermAnswer('allow_once')   # ← 写死
command! AgentPermReject call session.PermAnswer('reject_once') # ← 写死
```

**真实桥的形状**（2026-12-14 读本机安装的桥的源码）：

| 桥 | 源码位置 | 构造 |
|---|---|---|
| claude-agent-acp | `dist/permissions/options/shared.js` | `allowOnce(name="Yes")` → `{optionId:"allow-once", name, kind:"allow_once"}`；`allowWithUpdates(name)` → `{optionId:"allow-with-updates", name, kind:"allow_always"}`；`reject(name="No")` → `{optionId:"reject", name, kind:"reject_once"}`。`withOptionalUpdate` 在有 changeSet 时发 **3 个**选项 |
| pi-acp | `dist/index.js:1019` | `CONFIRM_PERMISSION_OPTIONS = [{optionId:"yes", name:"Yes", kind:"allow_once"}, {optionId:"no", name:"No", kind:"reject_once"}]`；扩展多选是 `choice-N`（**全是 allow 类**） |
| mock（现状） | `t/mock_agent.py:232` | `{optionId:"allow_once", kind:"allow_once", text:"允许一次"}`——**optionId == kind**，还有真实桥不发的 `text` |

## Goals / Non-Goals

**Goals**：回发的 optionId 一定是请求里真实存在的；选项名显示对；mock 不再掩护这类 bug。

**Non-Goals**：数字键、醒目权限块、「总是允许」的独立入口、改任何命令名 / 键位 / 行文本。

## Decisions

### D1：挂起权限的状态——一个布尔 + 三个字段，一处清理

```vim
var perm_pending = false               # 新增：**是否**有挂起的权限请求（唯一的判据）
var perm_id_pending: any = v:null      # 挂起请求的 id（原类型 number、0 作哨兵——见下）
var perm_options: list<string> = []    # 新增：各选项的 optionId（回发用）
var perm_kinds: list<string> = []      # 新增：各选项的 kind（找允许 / 拒绝类用）

def ClearPendingPerm()
  perm_pending = false
  perm_id_pending = v:null
  perm_options = []
  perm_kinds = []
enddef
```

**为什么不能再用 `perm_id_pending == 0` 表示「无挂起」**（2026-12-15 真机发现）：claude-agent-acp 的权限请求 **id 从 0 开始**——三次真机运行全是 `"id": 0`。插件把 0 当成「没有挂起」，于是**真实 claude 的第一个权限请求永远答不了**：`PermAnswer` 的守卫直接 `return`，那一轮卡死。这比 optionId 的问题更靠前——**不修它，optionId 的修复根本到不了 agent**。mock 的 id 是 `900 + uid`，永远是正数，同样把它掩护了。

JSON-RPC 2.0 规范对 id 的要求：**「MUST contain a String, Number, or NULL value」**——0 合法、负数没被禁、字符串也合法。所以**任何数值哨兵都不可靠**，用独立的布尔。

- **`perm_pending` 是唯一的判据**：所有「有没有挂起」的判断（原来 6 处 `perm_id_pending == 0 / != 0`）全部改用它
- **`perm_id_pending` 只在回发时取值**，类型放宽为 `any`（规范允许 String id；vim9 下 `v:null` 赋给 number 变量会炸 E1012，所以要先判 `perm_pending` 再取）
- **`PendingPerm()` 对外的返回不变**（number）：有挂起时返回 id（可能是 0），无挂起时返回 **`-1`**——测试里 18 处 `PendingPerm() > 0` 当锚的写法对 `-1` 成立；对 `id = 0` 的挂起**会失效**（`0 > 0` 为假）——那些测试用的是 mock（id 是 900+），不受影响；但新测试要用别的锚（见 tasks）
- **两个列表的下标对齐**：同一个 `opts` 两次 `mapnew`
- **`ClearPendingPerm()` 的 4 个调用点**不变（Stop / Cancel / PermAnswer / 轮次结束）——布尔和三个字段在同一处清，不会再出现「两处要一起清」的坑

### D2：答复按 kind 找

```vim
# 返回请求里第一个 kind 以 prefix 开头的选项的 optionId；没有 → ''
export def FirstOptionKind(prefix: string): string
  for i in range(len(perm_kinds))
    if stridx(perm_kinds[i], prefix) == 0      # 前缀匹配（不用正则——kind 里没有特殊字符，但别引入正则坑）
      return perm_options[i]
    endif
  endfor
  return ''
enddef

export def PermAllow()
  if !perm_pending
    render.Log('UI', '当前没有挂起的权限请求')
    return
  endif
  var oid = FirstOptionKind('allow')
  if oid ==# ''
    render.Log('PERM', '请求里没有允许类选项，未发送')
    return
  endif
  PermAnswer(oid)
enddef

export def PermReject()                        # 同上，prefix = 'reject'
```

- **为什么按 kind 不按 optionId**：ACP 的 `PermissionOption = {optionId, name, kind}`，`kind` 是枚举、`optionId` 是 agent 自定的。两个真实桥的 optionId 都不等于 kind
- **前缀匹配 `allow` / `reject`**：四个枚举值 `allow_once` / `allow_always` / `reject_once` / `reject_always` 都是这两个前缀。`y` 取到的**第一个** allow 类——claude 的顺序是 `allow-once` 在 `allow-with-updates` 之前，所以 `y` 仍是一次性允许（与旧行为一致）
- **找不到时提示不发**，不回退硬编码。pi 的 `choice-N` 形态全是 allow 类，按 `n` 会走到这里——旧行为是回发 `reject_once`，一个不存在的选项
- **`PermAnswer(optionId)` 保持通用**（测试与探针可能直接调它），只是不再被 `y` / `n` 直接用

### D3：选项名——回退链

```vim
var names = opts->mapnew((_: number, o: dict<any>): string => {
  var t = o->get('text', '')
  if t !=# ''
    return t
  endif
  var n = o->get('name', '')
  if n !=# ''
    return n
  endif
  return o->get('optionId', '?')
})
```

- **逐个判空，不用嵌套 `get` 的默认值**：`get('text', fallback)` 在**键存在但值是空串**时返回空串、不回退（复审实测）
- **行文本不变**：仍是 `[PERM] Agent 请求权限 → y 允许 / n 拒绝  [允许一次 | 拒绝]`——27 处代码以 `Agent 请求权限` 为锚

### D4：调用方——命令名与键位不变，内部经 `PermAllow` / `PermReject`

```vim
" plugin
command! AgentPermAllow call session.PermAllow()
command! AgentPermReject call session.PermReject()
" render.vim SetupWindow
nnoremap <buffer> y … session#PermAllow()<CR>
nnoremap <buffer> n … session#PermReject()<CR>
```

- 50 处测试用 `:AgentPermAllow` / `:AgentPermReject`，README 与用户 vimrc 也用——**命令名不动**
- `y` / `n` 在聊天窗的语义不变，只是不再写死

### D5：mock 夹具改成真实形状

```python
"options": [
    {"optionId": "allow-once", "name": "Yes", "kind": "allow_once"},   # claude-agent-acp 的真实形状
    {"optionId": "reject", "name": "No", "kind": "reject_once"},
],
```

- **optionId 故意不等于 kind**——这是夹具存在的意义：再有人写死 optionId，`AgentPermAllow` 发出去的就是 `allow-once` 而测试的 mock 认得它；写死 `allow_once` 的话 mock 收到一个不认识的 id、那一轮永远挂着、测试超时变红
- **只发 `name` 不发 `text`**——与两个真实桥一致
- **mock 自己也写死了——第三处**：`on_client_response` 里 `approved = … and outcome.get("optionId") == "allow_once"`。这是 bug 能活到现在的完整闭环：**插件写死回发 `allow_once` → mock 按同一个字面值判「批准」→ 测试绿**。插件和夹具用同一个错误假设互相验证。改成「按它自己发出去的选项判断」：mock 记住 `self.perm_options`，收到答复时查 optionId 在不在里面、对应的 `kind` 是不是 allow 类——收到**不认识**的 optionId 时像真实 agent 一样报错（回一个 error 响应），而不是静默当「拒绝」
- **mock 只发 `name` 不发 `text`**——与两个真实桥一致

## Risks / Trade-offs

- **mock 改形状会让探针的真机流量样本（`t/replay/*.jsonl`）与 mock 不一致**：回放样本是 claude 的真实流量（`allow-once`），mock 改完反而**与真实一致**了——这是好事，不是风险
- **`y` 取第一个 allow 类**：若某个 agent 把 `allow_always` 排在 `allow_once` 前面，`y` 就变成「总是允许」。两个真实桥都不是这个顺序。可接受，记入已知边界
- **既有测试可能依赖「mock 认识 `allow_once`」**：改 mock 后所有 `AgentPermAllow` 走的都是 `allow-once`——只要 mock 的答复处理改成按请求里的 optionId 判断，50 处调用行为不变
