#!/bin/bash
# 验证额度板按 Magpie 平台全量展示（非 Magpie/Agy 二分）。
set -euo pipefail
cd "$(dirname "$0")/.."

LOG="build/touchbar-debug.log"
APP="/Applications/TouchBar.app"

./scripts/build.sh
pkill -x TouchBar 2>/dev/null || true
rm -rf "$APP"
cp -R build/TouchBar.app "$APP"

defaults write com.yanghuanrong.touchbar showQuotaWidgets -bool true
defaults write com.yanghuanrong.touchbar quotaWidgetWidth -int 220
: > "$LOG"
open "$APP"
sleep 2
osascript -e 'tell application "Finder" to activate' >/dev/null 2>&1 || true
sleep 1.2

# 等网关额度拉取完成（异步，崩溃修复后应有 MagpieQuotaStore.refresh）
for _ in 1 2 3 4 5 6 7 8; do
  if grep -q "MagpieQuotaStore.refresh count=[1-9]" "$LOG" 2>/dev/null; then
    break
  fi
  sleep 0.4
done

/usr/bin/swift -e '
import Foundation
DistributedNotificationCenter.default().postNotificationName(
  Notification.Name("com.yanghuanrong.touchbar.debug.probe-widgets"),
  object: nil,
  userInfo: nil,
  deliverImmediately: true
)
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
'
sleep 1.5

LINE=$(grep "debugWidgets" "$LOG" | tail -1 || true)
BOARD=$(grep "quotaBoard chips=[1-9]" "$LOG" | tail -1 || true)
if [[ -z "$BOARD" ]]; then
  BOARD=$(grep "quotaBoard chips=" "$LOG" | tail -1 || true)
fi
echo "widgets: $LINE"
echo "board:   $BOARD"

if [[ -z "$LINE" ]]; then
  echo "FAIL: 无 debugWidgets 日志"
  exit 1
fi

if ! echo "$LINE" | grep -q 'widget.quotas'; then
  echo "FAIL: identifiers 缺少 quotas board"
  exit 1
fi

if [[ -z "$BOARD" ]]; then
  echo "FAIL: 无 quotaBoard 刷新日志"
  exit 1
fi

CHIPS=$(echo "$BOARD" | grep -oE 'chips=[0-9]+' | head -1 | cut -d= -f2)
WIDTH=$(echo "$BOARD" | grep -oE 'width=[0-9]+' | head -1 | cut -d= -f2)
if [[ "${CHIPS:-0}" -lt 2 ]]; then
  echo "FAIL: 平台 chip 数量过少 chips=$CHIPS（应展示 Magpie 全部额度）"
  exit 1
fi
# 额度板必须窄，避免挤掉 Dock
if [[ "${WIDTH:-999}" -gt 240 ]]; then
  echo "FAIL: quota board 过宽 width=$WIDTH（会挤掉 Dock）"
  exit 1
fi

# 应带多窗口标签（5h/7d/Wk 等），而不是只有单一百分比
if ! echo "$BOARD" | grep -qE '5h|7d|Wk|CM'; then
  echo "FAIL: labels 缺少窗口缩写（5h/7d/Wk）: $BOARD"
  exit 1
fi

# 不应再按 magpie/agy 产品二分
if echo "$LINE" | grep -q 'widget.magpie\|widget.agy'; then
  echo "FAIL: 仍在使用旧的 magpie/agy 二分 identifiers"
  exit 1
fi

echo "PASS: quota board shows $CHIPS chips in width=$WIDTH (dock reserved)"
exit 0
