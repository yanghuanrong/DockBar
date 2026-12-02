#!/bin/bash
# 自动验证：dismiss→present（模拟切 Cursor F 键再切回）后，不应残留可见关闭钮 x。
set -euo pipefail
cd "$(dirname "$0")/.."

LOG="build/touchbar-debug.log"
APP="/Applications/TouchBar.app"
MARKER_BEGIN="debugSimulateFnCycle begin"
MARKER_DONE="debugSimulateFnCycle done"

post_note() {
  local name="$1"
  /usr/bin/swift -e "
import Foundation
DistributedNotificationCenter.default().postNotificationName(
  Notification.Name(\"$name\"),
  object: nil,
  userInfo: nil,
  deliverImmediately: true
)
RunLoop.main.run(until: Date().addingTimeInterval(0.15))
"
}

echo "== build & install =="
./scripts/build.sh
pkill -x TouchBar 2>/dev/null || true
rm -rf "$APP"
cp -R build/TouchBar.app "$APP"
: > "$LOG"
open "$APP"
sleep 2

if ! pgrep -x TouchBar >/dev/null; then
  echo "FAIL: TouchBar 未启动"
  exit 1
fi

echo "== simulate Fn dismiss/represent =="
post_note "com.yanghuanrong.touchbar.debug.simulate-fn-cycle"

# 等异步探针写完日志
for _ in $(seq 1 40); do
  if grep -q "$MARKER_DONE" "$LOG" 2>/dev/null; then
    break
  fi
  sleep 0.25
done

echo "== log tail =="
grep -E "CLOSE_PROBE|debugSimulateFnCycle|TouchBarBridge.present" "$LOG" || true

if ! grep -q "$MARKER_BEGIN" "$LOG"; then
  echo "FAIL: 未收到 simulate 通知（App 可能没在跑或通知名不对）"
  exit 1
fi

if ! grep -q "$MARKER_DONE" "$LOG"; then
  echo "FAIL: 探针未完成"
  exit 1
fi

SCRUB=$(grep "CLOSE_PROBE tag=after-scrub" "$LOG" | tail -1 || true)
DONE=$(grep "$MARKER_DONE" "$LOG" | tail -1 || true)
PRESENT=$(grep "presentNow reason=debug-fn-return" "$LOG" | tail -1 || true)

echo "present: $PRESENT"
echo "after-scrub: $SCRUB"
echo "done: $DONE"

VISIBLE_SCRUB=$(echo "$SCRUB" | grep -oE 'visible=[0-9]+' | head -1 | cut -d= -f2)
VISIBLE_DONE=$(echo "$DONE" | grep -oE 'visibleClose=[0-9]+' | head -1 | cut -d= -f2)
ESC_ITEM=$(echo "$DONE" | grep -oE 'escItem=(true|false)' | head -1 | cut -d= -f2)
ESC_ID=$(echo "$DONE" | grep -oE 'escId=[^ ]+' | head -1 | cut -d= -f2)
TRAY=$(grep "TouchBarBridge.present placement=0" "$LOG" | tail -1 | grep -oE 'tray=(true|false)' | head -1 | cut -d= -f2 || true)

# 配置不变量：Escape replacement 必须在，Control Strip 模式不得传 tray
if [[ "$ESC_ITEM" != "true" ]]; then
  echo "FAIL: escape replacement item 未创建 escItem=$ESC_ITEM escId=$ESC_ID"
  exit 1
fi
if [[ "$ESC_ID" != *esc.spacer ]]; then
  echo "FAIL: escapeKeyReplacementItemIdentifier 丢失 escId=$ESC_ID"
  exit 1
fi
if [[ "${TRAY:-true}" != "false" ]]; then
  echo "FAIL: placement=0 时仍传了 tray（会出 x） tray=$TRAY"
  exit 1
fi
if [[ "${VISIBLE_SCRUB:-1}" != "0" || "${VISIBLE_DONE:-1}" != "0" ]]; then
  echo "FAIL: 切回后仍有可见关闭钮 visible_scrub=${VISIBLE_SCRUB:-?} visible_done=${VISIBLE_DONE:-?}"
  exit 1
fi

# 可选：真实切 Cursor 再切回（本机有 Cursor 才跑）
CURSOR_BIN="/Applications/Cursor.app"
if [[ -d "$CURSOR_BIN" ]]; then
  echo "== live switch Cursor -> Finder =="
  osascript -e 'tell application "Finder" to activate' || true
  sleep 0.8
  post_note "com.yanghuanrong.touchbar.debug.probe-close"
  sleep 0.4
  osascript -e 'tell application "Cursor" to activate' || true
  sleep 1.2
  osascript -e 'tell application "Finder" to activate' || true
  sleep 1.2
  post_note "com.yanghuanrong.touchbar.debug.probe-close"
  sleep 0.5
  LIVE=$(grep "CLOSE_PROBE tag=manual-probe" "$LOG" | tail -1 || true)
  echo "live-probe: $LIVE"
  LIVE_VIS=$(echo "$LIVE" | sed -n 's/.*visible=\([0-9]*\).*/\1/p')
  if [[ "${LIVE_VIS:-1}" != "0" ]]; then
    echo "FAIL: 真实切 Cursor 再切回后仍有可见关闭钮 visible=$LIVE_VIS"
    exit 1
  fi
else
  echo "== skip live Cursor switch (Cursor.app 不存在) =="
fi

echo "PASS: close-box probe ok"
exit 0
