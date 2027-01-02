#!/bin/bash
# 验证「鼠标滑入 Touch Bar」底边触发窗、假光标叠加、悬停命中与退出清理。
set -euo pipefail
cd "$(dirname "$0")/.."

LOG="$HOME/Library/Application Support/DockBar/dockbar-debug.log"
APP="/Applications/DockBar.app"

if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

./scripts/build.sh
pkill -x DockBar 2>/dev/null || true
sleep 0.4
rm -rf "$APP"
cp -R build/DockBar.app "$APP"

defaults write com.yanghuanrong.dockbar mouseSupportEnabled -bool true
: > "$LOG"
open "$APP"
sleep 2.2
osascript -e 'tell application "Finder" to activate' >/dev/null 2>&1 || true
sleep 0.8

/usr/bin/swift -e '
import Foundation
for name in [
    "com.yanghuanrong.dockbar.debug.probe-dock",
    "com.yanghuanrong.dockbar.debug.probe-mouse",
    "com.yanghuanrong.dockbar.debug.simulate-mouse"
] {
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name(name),
        object: nil,
        userInfo: nil,
        deliverImmediately: true
    )
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
}
'
sleep 0.8

DOCK_LINE=$(grep "debugDock " "$LOG" | tail -1 || true)
MOUSE_LINE=$(grep "debugMouse " "$LOG" | tail -1 || true)
SIM_LINE=$(grep "debugSimulateMouse " "$LOG" | tail -1 || true)

echo "dock:  $DOCK_LINE"
echo "mouse: $MOUSE_LINE"
echo "sim:   $SIM_LINE"

if [[ -z "$DOCK_LINE" ]] || ! echo "$DOCK_LINE" | grep -q "containerHidden=false"; then
    echo "FAIL: Dock 容器异常或黑屏"
    exit 1
fi
if [[ -z "$MOUSE_LINE" ]] || ! echo "$MOUSE_LINE" | grep -q "panelVisible=true"; then
    echo "FAIL: 底部触发窗未显示"
    exit 1
fi
if [[ -z "$SIM_LINE" ]] || ! echo "$SIM_LINE" | grep -q "enterCursor=true moved=true"; then
    echo "FAIL: 假光标未正常叠加或移动"
    exit 1
fi
if ! echo "$SIM_LINE" | grep -q "exitCleaned=true"; then
    echo "FAIL: 退出后未清理假光标或悬停态"
    exit 1
fi

echo "PASS: Touch Bar mouse support verified"
exit 0
