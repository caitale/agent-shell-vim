#!/bin/sh
# run_xterm_rev.sh — 驱动「Vim → 终端」方向的会话互通验证（手动跑，耗少量 token）
#   sh t/run_xterm_rev.sh claude
#   sh t/run_xterm_rev.sh pi
#
# Vim 里（headless 探针）开一条会话说暗号 → 终端里 CLI --resume 问暗号。
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
AGENT="${1:-claude}"
PROJ=/tmp/as_xterm_rev/proj
rm -rf /tmp/as_xterm_rev && mkdir -p "$PROJ"
CODE="XV-$(head -c 6 /dev/urandom | xxd -p | tr 'a-f' 'A-F')-$(head -c 3 /dev/urandom | xxd -p | tr 'a-f' 'A-F')"
rm -f /tmp/as_xterm_rev_vim.txt
echo "== [$AGENT] ① Vim 里开一条会话，说暗号 =="
AS_XV_AGENT=$AGENT AS_XV_CODE=$CODE AS_XV_DIR=$PROJ \
  timeout 90 vim -Nu NONE -n -es -S $ROOT/t/probe_terminal_handoff_rev.vim -c 'qa!' > /tmp/as_xterm_rev_err.txt 2>&1
echo "  exit=$?"
cat /tmp/as_xterm_rev_vim.txt 2>/dev/null | sed 's/^/  /'
SID=$(grep '^SID ' /tmp/as_xterm_rev_vim.txt 2>/dev/null | sed 's/^SID //')
if [ -z "$SID" ]; then
  echo "!! Vim 侧没建出会话，中止"
  head -5 /tmp/as_xterm_rev_err.txt
  exit 1
fi
echo "  暗号: $CODE"
echo "  Vim 会话 id: $SID"

echo
echo "== [$AGENT] ② 终端里 resume 它，问暗号——认吗 =="
cd "$PROJ" || exit 1
if [ "$AGENT" = "claude" ]; then
  OUT=$(claude -p --output-format=json -r "$SID" "What was the secret code word I asked you to remember earlier in this conversation? Reply with the code word only." 2>/dev/null)
  REPLY=$(printf '%s\n' "$OUT" | grep '"session_id"' | tail -1 | sed 's/.*"result":"\([^"]*\)".*/\1/')
  RSID=$(printf '%s\n' "$OUT" | grep '"session_id"' | tail -1 | sed 's/.*"session_id":"\([^"]*\)".*/\1/')
else
  OUT=$(env -u NODE_OPTIONS pi -p --mode json --session "$SID" "What was the secret code word I asked you to remember earlier in this conversation? Reply with the code word only." 2>/dev/null)
  REPLY=$(printf '%s\n' "$OUT" | grep -o '"text":"[^"]*"' | grep -v 'secret code word I asked' | tail -1 | sed 's/"text":"\([^"]*\)"/\1/')
  RSID=$(printf '%s\n' "$OUT" | grep '"type":"session"' | head -1 | sed 's/.*"id":"\([^"]*\)".*/\1/')
fi
echo "  终端里的回复: ${REPLY:-（空）}"
echo "  终端这次跑在哪个会话上: ${RSID:-（未知）}"
if [ "$REPLY" = "$CODE" ]; then
  echo "  ✓ 答对了——Vim 里说的暗号，终端里接得上"
  RES=0
else
  echo "  ✗ 没答对（期望 $CODE）"
  echo "  原始输出前 300 字："
  printf '%s\n' "$OUT" | head -c 300
  RES=1
fi
cd "$ROOT" || exit 1
exit $RES
