#!/bin/bash
# 用法:
#   ./scripts/bump-version.sh              # 只把 VERSION 同步进 Info.plist
#   ./scripts/bump-version.sh 0.2.1        # 设营销版本，build +1
#   ./scripts/bump-version.sh 0.2.1 12     # 设营销版本与 build
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION_FILE="VERSION"
PLIST="Resources/Info.plist"

if [[ ! -f "$VERSION_FILE" ]]; then
  echo "0.1.0" > "$VERSION_FILE"
  echo "1" >> "$VERSION_FILE"
fi

CURRENT_SHORT="$(sed -n '1p' "$VERSION_FILE")"
CURRENT_BUILD="$(sed -n '2p' "$VERSION_FILE")"

NEW_SHORT="${1:-$CURRENT_SHORT}"
if [[ $# -ge 2 ]]; then
  NEW_BUILD="$2"
elif [[ $# -ge 1 ]]; then
  NEW_BUILD="$((CURRENT_BUILD + 1))"
else
  NEW_BUILD="$CURRENT_BUILD"
fi

printf '%s\n%s\n' "$NEW_SHORT" "$NEW_BUILD" > "$VERSION_FILE"

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $NEW_SHORT" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $NEW_BUILD" "$PLIST"

echo "Version -> $NEW_SHORT ($NEW_BUILD)"
echo "Updated $VERSION_FILE and $PLIST"
