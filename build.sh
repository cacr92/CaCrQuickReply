#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
swift build -c "$CONFIG"

APP="build/QuickReply.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/$CONFIG/QuickReply" "$APP/Contents/MacOS/QuickReply"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"

# Ad-hoc signature so macOS treats it as a proper app bundle.
# note: TCC (accessibility) grants are tied to the signature, so a rebuild may need re-approval.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "构建完成: $APP"
echo "运行: open \"$APP\""
