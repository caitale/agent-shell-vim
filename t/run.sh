#!/bin/sh
# run.sh — agent-shell headless 测试入口
# 判定以断言结果文件为准（vim -es 的退出码会被脚本内历史错误污染，
# 不可靠——M2 实证），vim 失败码忽略。
cd "$(dirname "$0")/.."   # 仓库根

echo "== agent-shell test (vim: $(vim --version | head -1 | cut -d' ' -f-2)) =="
rm -f /tmp/agent_shell_test_result.txt
vim -Nu NONE -n -es -S t/test_protocol_session.vim -c 'qa!' || true
# M3：MOCK_SESS_MODE 子进程场景（empty/paged 各一个 vim 进程）
for MODE in empty paged; do
  MOCK_SESS_MODE=$MODE vim -Nu NONE -n -es -S t/test_sess_modes.vim -c 'qa!' || true
  cat /tmp/agent_shell_sess_mode_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
done
# M4：usage 降级（used_only）
MOCK_USAGE_MODE=used_only vim -Nu NONE -n -es -S t/test_usage_mode.vim -c 'qa!' || true
cat /tmp/agent_shell_usage_mode_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
MOCK_NO_MODES=1 vim -Nu NONE -n -es -S t/test_no_modes.vim -c 'qa!' || true
cat /tmp/as_no_modes_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# token 级流式拼接（2026-11-22 pi 真实试用暴露的碎屏 bug 回归）
MOCK_STREAM_MODE=token vim -Nu NONE -n -es -S t/test_stream_mode.vim -c 'qa!' || true
cat /tmp/as_stream_mode_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# 视图尾部跟随（add-scroll-follow：真实窗口 + 光标锚断言）
vim -Nu NONE -n -es -S t/test_scroll_follow.vim -c 'qa!' || true
cat /tmp/as_scroll_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# verbose stderr 分级（2026-12-06：适配器诊断日志 [LOG] 不再染红）
MOCK_STDERR_DIAG=1 vim -Nu NONE -n -es -S t/test_verbose_stderr.vim -c 'qa!' || true
cat /tmp/as_verbose_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# :AgentPick 命令面（交互本体 headless 不可测——inputlist 会中断脚本；钉注册/寻址/名单）
vim -Nu NONE -n -es -S t/test_pick_cmd.vim -c 'qa!' || true
cat /tmp/as_pick_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# add-context-and-cancel：轮次取消（MOCK_SLOW_TURN 慢轮次夹具）
MOCK_SLOW_TURN=30 vim -Nu NONE -n -es -S t/test_cancel.vim -c 'qa!' || true
cat /tmp/as_cancel_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# add-context-and-cancel：上下文注入 + 权限挂起态取消
vim -Nu NONE -n -es -S t/test_context.vim -c 'qa!' || true
cat /tmp/as_context_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# 取消超时兜底（桥不响应：MOCK_CANCEL_IGNORE）
MOCK_SLOW_TURN=30 MOCK_CANCEL_IGNORE=1 vim -Nu NONE -n -es -S t/test_cancel_timeout.vim -c 'qa!' || true
cat /tmp/as_cancel_to_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# steering 首探错误时附件保留（复审 FAIL 项回归）
MOCK_STEER=err vim -Nu NONE -n -es -S t/test_steer_err_ctx.vim -c 'qa!' || true
cat /tmp/as_steer_err_ctx_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# 上下文命令的映射形态（真实按键流：feedkeys，不用 :normal）
vim -Nu NONE -n -es -S t/test_ctx_mappings.vim -c 'qa!' || true
cat /tmp/as_ctx_map_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# 用户消息本地回显（真实桥形态：MOCK_NO_USER_ECHO 模拟 claude/pi 不推 user_message_chunk）
MOCK_NO_USER_ECHO=1 vim -Nu NONE -n -es -S t/test_user_echo.vim -c 'qa!' || true
cat /tmp/as_user_echo_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# 回显去重（默认形态：mock 会推 user_message_chunk——去重逻辑的测试对象）
vim -Nu NONE -n -es -S t/test_user_echo_dedupe.vim -c 'qa!' || true
cat /tmp/as_dedupe_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# 回显与附件的交互：带附件的转向只回显用户文字；回显在 Commit 之前
vim -Nu NONE -n -es -S t/test_echo_attachments.vim -c 'qa!' || true
cat /tmp/as_echo_att_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
# M5 steering：四模式子进程
for SMODE in preset_none new_turn err queued queued_reject; do
  MOCK_STEER=$SMODE vim -Nu NONE -n -es -S t/test_steer_modes.vim -c 'qa!' || true
  cat /tmp/as_steer_mode_result.txt >> /tmp/agent_shell_test_result.txt 2>/dev/null
done
echo "---- results ----"
cat /tmp/agent_shell_test_result.txt
if grep -q FAIL /tmp/agent_shell_test_result.txt; then
  echo "TEST FAILED"
  exit 1
fi
echo "TEST OK"
