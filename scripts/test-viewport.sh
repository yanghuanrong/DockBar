#!/bin/bash
# 验证：Dock 视口随「总宽 − 额度」顶满；不再缩成半条黑边。
set -euo pipefail
cd "$(dirname "$0")/.."

LOG="build/touchbar-debug.log"
APP="/Applications/TouchBar.app"

echo "== build & install =="
./scripts/build.sh
pkill -x TouchBar 2>/dev/null || true
rm -rf "$APP"
cp -R build/TouchBar.app "$APP"

defaults write com.yanghuanrong.touchbar showControlStrip -bool true
defaults write com.yanghuanrong.touchbar showQuotaWidgets -bool true
defaults write com.yanghuanrong.touchbar quotaWidgetWidth -int 220
defaults write com.yanghuanrong.touchbar dockIconSpacing -int 2
defaults delete com.yanghuanrong.touchbar dockViewportWidth 2>/dev/null || true
: > "$LOG"
open "$APP"
sleep 2.5

if ! pgrep -x TouchBar >/dev/null; then
  echo "FAIL: TouchBar 未启动"
  exit 1
fi

for _ in $(seq 1 30); do
  if grep -qE "viewport spacing=.*dock=[0-9]+" "$LOG" 2>/dev/null; then
    break
  fi
  sleep 0.2
done

# 取 reconcile 之后的最后一条 viewport（通常更宽）
LINE=$(grep -E "viewport spacing=.*dock=[0-9]+" "$LOG" | tail -1 || true)
echo "log: $LINE"
GEOM=$(grep "TB_GEOM" "$LOG" | tail -1 || true)
echo "geom: $GEOM"
RECON=$(grep "reconcileWidth\|measuredContentWidth" "$LOG" | tail -5 || true)
echo "recon: $RECON"

if [[ -z "$LINE" ]]; then
  echo "FAIL: 没有 viewport 日志"
  exit 1
fi

VIEW=$(echo "$LINE" | grep -oE 'view=[0-9]+' | head -1 | cut -d= -f2)
CONTENT=$(echo "$LINE" | grep -oE 'content=[0-9]+' | head -1 | cut -d= -f2)
DOCK=$(echo "$LINE" | grep -oE 'dock=[0-9]+' | head -1 | cut -d= -f2)
WIDGET=$(echo "$LINE" | grep -oE 'widget=[0-9]+' | head -1 | cut -d= -f2)

if [[ "${VIEW:-0}" -lt 500 ]]; then
  echo "FAIL: viewport too narrow view=${VIEW:-0}"
  exit 1
fi

if [[ "${VIEW:-0}" -ne "${DOCK:-0}" ]]; then
  echo "FAIL: view(${VIEW:-0}) != dock(${DOCK:-0})"
  exit 1
fi

SUM=$(( ${WIDGET:-0} + ${DOCK:-0} ))
# 本机 Function Row App 区约 828
if [[ "$SUM" -lt 780 ]]; then
  echo "FAIL: widget+dock=$SUM too small (expect ~828)"
  exit 1
fi

echo "PASS: viewport filled view=$VIEW dock=$DOCK widget=$WIDGET sum=$SUM content=$CONTENT"
exit 0
