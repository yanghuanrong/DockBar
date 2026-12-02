#!/bin/bash
# 验证：通知打开设置面板后，进程中存在标题为「TouchBar 设置」的窗口。
set -euo pipefail
cd "$(dirname "$0")/.."

LOG="build/touchbar-debug.log"
APP="/Applications/TouchBar.app"

./scripts/build.sh
pkill -x TouchBar 2>/dev/null || true
rm -rf "$APP"
cp -R build/TouchBar.app "$APP"
: > "$LOG"
open "$APP"
sleep 2

/usr/bin/swift -e '
import Foundation
DistributedNotificationCenter.default().postNotificationName(
  Notification.Name("com.yanghuanrong.touchbar.debug.show-settings"),
  object: nil,
  userInfo: nil,
  deliverImmediately: true
)
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
'
sleep 0.8

if ! grep -q "settingsPanel.show" "$LOG"; then
  echo "FAIL: 未收到打开设置面板日志"
  exit 1
fi

VISIBLE=$(grep "settingsPanel.visible=" "$LOG" | tail -1 || true)
echo "log: $VISIBLE"
if ! echo "$VISIBLE" | grep -q "settingsPanel.visible=true"; then
  echo "FAIL: 设置窗口未显示"
  exit 1
fi
if ! echo "$VISIBLE" | grep -q "title=TouchBar 设置"; then
  echo "FAIL: 设置窗口标题不对"
  exit 1
fi
if ! echo "$VISIBLE" | grep -qE 'widget=[0-9]+'; then
  echo "FAIL: 设置日志缺少 widget 宽度"
  exit 1
fi
if ! echo "$VISIBLE" | grep -qE 'dock=[0-9]+'; then
  echo "FAIL: 设置日志缺少 dock 宽度"
  exit 1
fi
if ! echo "$VISIBLE" | grep -qE 'spacing=[0-9]+'; then
  echo "FAIL: 设置日志缺少 spacing"
  exit 1
fi

echo "PASS: settings panel visible with layout widths"
exit 0
