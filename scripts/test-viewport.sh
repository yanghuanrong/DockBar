#!/bin/bash
# 验证：maxVisibleApps=N 时视口窄于内容（items>N 则可滚动）。
set -euo pipefail
cd "$(dirname "$0")/.."

LOG="build/touchbar-debug.log"
APP="/Applications/TouchBar.app"

echo "== build & install =="
./scripts/build.sh
pkill -x TouchBar 2>/dev/null || true
rm -rf "$APP"
cp -R build/TouchBar.app "$APP"

# 强制较小可视数量，方便断言可滚动
defaults write com.yanghuanrong.touchbar maxVisibleApps -int 6
: > "$LOG"
open "$APP"
sleep 2

if ! pgrep -x TouchBar >/dev/null; then
  echo "FAIL: TouchBar 未启动"
  exit 1
fi

# 等 rebuild / viewport 日志
for _ in $(seq 1 20); do
  if grep -q "viewport n=6" "$LOG" 2>/dev/null; then
    break
  fi
  sleep 0.2
done

LINE=$(grep "viewport n=6" "$LOG" | tail -1 || true)
echo "log: $LINE"

if [[ -z "$LINE" ]]; then
  echo "FAIL: 没有 viewport 日志"
  exit 1
fi

VIEW=$(echo "$LINE" | grep -oE 'view=[0-9]+' | head -1 | cut -d= -f2)
CONTENT=$(echo "$LINE" | grep -oE 'content=[0-9]+' | head -1 | cut -d= -f2)
ITEMS=$(echo "$LINE" | grep -oE 'items=[0-9]+' | head -1 | cut -d= -f2)
SCROLLABLE=$(echo "$LINE" | grep -oE 'scrollable=(true|false)' | head -1 | cut -d= -f2)

# 视口应按约 6*40 + 间距，远小于旧的 1000 / 整条 TB
if [[ "${VIEW:-0}" -ge 500 ]]; then
  echo "FAIL: 视口仍然过宽 view=$VIEW（应受 maxVisibleApps 约束）"
  exit 1
fi

if [[ "${ITEMS:-0}" -gt 6 && "$SCROLLABLE" != "true" ]]; then
  echo "FAIL: items=$ITEMS > 6 但 scrollable=$SCROLLABLE content=$CONTENT view=$VIEW"
  exit 1
fi

if [[ "${CONTENT:-0}" -lt "${VIEW:-0}" ]]; then
  echo "FAIL: content 小于 view content=$CONTENT view=$VIEW"
  exit 1
fi

# present 后 viewport 也不应被系统拉满（日志形如 viewport=(258.0, 30.0)）
PRESENT=$(grep "presentNow reason=dock" "$LOG" | tail -1 || true)
PRESENT_VIEW=$(echo "$PRESENT" | sed -n 's/.*viewport=(\([0-9]*\).*/\1/p' | head -1 || true)
echo "present: $PRESENT"
if [[ -n "${PRESENT_VIEW:-}" && "$PRESENT_VIEW" -ge 500 ]]; then
  echo "FAIL: present 后 viewport 被拉宽 present_view=$PRESENT_VIEW"
  exit 1
fi

echo "PASS: viewport ok view=$VIEW content=$CONTENT items=$ITEMS scrollable=$SCROLLABLE"
exit 0
