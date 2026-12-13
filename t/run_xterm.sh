#!/bin/sh
# run_xterm.sh — 驱动「终端 ↔ Vim 会话互通」的验证（手动跑，耗少量 token）
#   sh t/run_xterm.sh claude      # 方向 ①：终端开会话 → Vim 列表 + 恢复 + 问暗号
#   sh t/run_xterm.sh pi
#
# 方向 ②（Vim → 终端）另由 run_xterm_rev.sh 驱动。
# 判定看各步的输出 + /tmp/as_xterm_vim_<agent>_*.txt。
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
AGENT="${1:-claude}"
PROJ=/tmp/as_xterm/proj
rm -rf /tmp/as_xterm && mkdir -p "$PROJ"
# 暗号：随机、带连字符，不会被巧合命中
CODE="XT-$(head -c 6 /dev/urandom | xxd -p | tr 'a-f' 'A-F')-$(head -c 3 /dev/urandom | xxd -p | tr 'a-f' 'A-F')"
cd "$PROJ" || exit 1

echo "== [$AGENT] ① 终端里开一条会话，说暗号 =="
if [ "$AGENT" = "claude" ]; then
  # stdout 是 JSON；第一行可能混进 stderr 的诊断行——逐行找 {" 开头且含 session_id 的
  OUT=$(claude -p --output-format=json "Remember this secret code word: $CODE. Reply with exactly: OK" 2>/dev/null)
  SID=$(printf '%s\n' "$OUT" | grep '"session_id"' | tail -1 | sed 's/.*"session_id":"\([^"]*\)".*/\1/')
  REPLY=$(printf '%s\n' "$OUT" | grep '"session_id"' | tail -1 | sed 's/.*"result":"\([^"]*\)".*/\1/')
else
  OUT=$(env -u NODE_OPTIONS pi -p --mode json "Remember this secret code word: $CODE. Reply with exactly: OK" 2>/dev/null)
  SID=$(printf '%s\n' "$OUT" | grep '"type":"session"' | head -1 | sed 's/.*"id":"\([^"]*\)".*/\1/')
  REPLY=$(printf '%s\n' "$OUT" | grep '"type":"message_end"\|"role":"assistant"' | tail -1 | cut -c1-80)
fi
echo "  暗号: $CODE"
echo "  终端会话 id: ${SID:-（没拿到）}"
echo "  终端那一轮的回复: ${REPLY:-(见原始输出)}"
if [ -z "$SID" ]; then
  echo "!! 没拿到会话 id，中止。原始输出前 400 字："
  printf '%s\n' "$OUT" | head -c 400
  exit 1
fi

echo
echo "== [$AGENT] ② Vim 里 session/list——终端那条列得出来吗 =="
AS_XT_AGENT=$AGENT AS_XT_MODE=list AS_XT_DIR=$PROJ AS_XT_SID=$SID AS_XT_CODE=$CODE \
  timeout 60 vim -Nu NONE -n -es -S $ROOT/t/probe_terminal_handoff.vim -c 'qa!' > /tmp/as_xterm_vim_err.txt 2>&1
echo "  exit=$?"
cat /tmp/as_xterm_vim_${AGENT}_list.txt | sed 's/^/  /'

echo
echo "== [$AGENT] ③ Vim 里恢复它，问暗号——接得上吗 =="
AS_XT_AGENT=$AGENT AS_XT_MODE=ask AS_XT_DIR=$PROJ AS_XT_SID=$SID AS_XT_CODE=$CODE \
  timeout 120 vim -Nu NONE -n -es -S $ROOT/t/probe_terminal_handoff.vim -c 'qa!' > /tmp/as_xterm_vim_err.txt 2>&1
echo "  exit=$?"
cat /tmp/as_xterm_vim_${AGENT}_ask.txt | sed 's/^/  /'
head -3 /tmp/as_xterm_vim_err.txt
