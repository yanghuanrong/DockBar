#!/bin/bash
# 验证：模拟长按后 Touch Bar 切到 actions 二级条（含退出等芯片）。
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
# 避免前台是 Cursor 等 F1–F12 App 时 present 被让出
osascript -e 'tell application "Finder" to activate' >/dev/null 2>&1 || true
sleep 0.8

/usr/bin/swift -e '
import Foundation
DistributedNotificationCenter.default().postNotificationName(
  Notification.Name("com.yanghuanrong.touchbar.debug.long-press"),
  object: nil,
  userInfo: nil,
  deliverImmediately: true
)
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
'
sleep 0.8

DONE=$(grep "debugLongPress done" "$LOG" | tail -1 || true)
echo "log: $DONE"

if [[ -z "$DONE" ]]; then
  echo "FAIL: 未看到 debugLongPress done"
  grep -E "debugLongPress|presentActions|presentNow reason=actions" "$LOG" || true
  exit 1
fi

if ! echo "$DONE" | grep -q 'mode=actions'; then
  echo "FAIL: 未进入 actions 模式"
  exit 1
fi

if ! echo "$DONE" | grep -q 'actions'; then
  echo "FAIL: defaultItemIdentifiers 未切到 actions"
  exit 1
fi

VIEWS=$(echo "$DONE" | grep -oE 'actionViews=[0-9]+' | head -1 | cut -d= -f2)
if [[ "${VIEWS:-0}" -lt 2 ]]; then
  echo "FAIL: 操作条子视图过少 actionViews=$VIEWS"
  exit 1
fi

if ! grep -q "presentNow reason=actions" "$LOG"; then
  echo "FAIL: 未 present actions 条"
  exit 1
fi

echo "PASS: long-press actions strip ok actionViews=$VIEWS"
exit 0
