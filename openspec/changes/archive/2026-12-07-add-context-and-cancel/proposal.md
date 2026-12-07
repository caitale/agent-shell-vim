# Proposal

## Why

对拍 agentic.nvim（Neovim 事实标杆，⭐658）全功能面后确认的三个高价值缺口，共享同一主题——**把用户代码上下文带进对话 + 给轮次装上刹车**：

1. **轮次无法取消**：长轮次跑偏时用户只能干等或 steer（M5-a），没有"停"。`session/cancel` 协议面 mock 夹具早已实现，**客户端从未发送过**。agentic.nvim 的 `stop_generation` 是其基础交互
2. **上下文注入靠手抄**：讨论"这个函数的报错"时用户要手动 `@file` 或复制粘贴。agentic.nvim 的 `add_selection`/`add_file`/`add_diagnostics` 是其招牌（README 前三屏）
3. **附件隐形**：M4 的图片附件是单槽 `pending_image`，挂上后聊天 buffer 里看不见、删不掉，只有发送后才有一行日志

## What Changes

- **`:AgentCancel` 轮次取消**：发送 `session/cancel`，轮次以 `stopReason=cancelled` 收尾；busy 清除、队列处理与正常结束一致；**挂起权限请求随取消一并拒绝**（否则 agent 端卡在等答复）
- **上下文注入三件套**：`:AgentAddFile [path]`（当前 buffer/指定路径）、`:AgentAddSelection`（visual 选区）、`:AgentAddDiagnostic`（光标行/当前 buffer 的诊断）——以 **`embeddedContext` 资源块**随下一次发送携带（ACP 标准：`{type:'resource', resource:{uri, text}}`），不膨胀 prompt 文本
- **附件可视化**：pending 附件从单槽扩为**列表**（图片 + 上下文资源块统一管理），聊天 buffer 渲染 `[CTX]` 待发区，`:AgentContextClear` 清空、`:AgentContextList` 查看
- **BREAKING**：无。`session.PendingImage()` 导出保留原语义（M4 既有契约），新增 `PendingContext()` 列表查询；`SendInput` 空输入放行条件从「仅图片」扩为「图片或上下文」（向后兼容：有图时行为不变，新增上下文-only 可发送）

## Capabilities

**Modified**：
- `acp-session`——新增「轮次取消」requirement（cancel 语义 + 权限挂起交互）
- `prod-features`——新增「上下文注入」requirement（三入口 + embeddedContext 携带 + 待发区渲染/管理）

## Impact

- **代码**：session.vim（Cancel 状态机 + 上下文槽扩列表 + 组包改 resource 块）；新模块 `context.vim`（注入入口：文件读取/选区提取/诊断采集）；render.vim（`[CTX]` 待发区渲染 + 删除键）
- **测试**：mock 夹具需补 `session/cancel` 的**真实取消语义**（当前 mock 对 cancel 只回 `{}`，轮次照常跑完——要让挂起轮次立即以 `cancelled` 收尾）；embeddedContext block 形状断言
- **风险**：
  - **embeddedContext 是 claude 桥私有扩展**（initialize 响应 `promptCapabilities.embeddedContext:true`）——**pi 桥是否支持未实证**。降级策略：preset 可声明 `context_mode: 'embed' | 'text'`，text 模式把资源内容作为普通 text block 拼入 prompt（ universally 兼容）
  - 诊断采集依赖 Vim 侧 LSP/diagnostic 插件（ALE / vim-lsp / CoC）——不同插件 quickfix 形态不同，首版只做 **quickfix 通用路径**（`getqflist()` + 当前 buffer 过滤），不绑特定插件
  - `session/cancel` 与 M5-a steering 的交互：busy 中 cancel 后到达的 steer 响应需按"轮次已死"处理（现有 HandleSteerError 的通用错误路径可覆盖，设计里明确）
