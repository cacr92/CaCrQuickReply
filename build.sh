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
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Compile the layered Liquid Glass icon (macOS 26+); AppIcon.icns is the fallback.
if xcrun --find actool >/dev/null 2>&1; then
    PARTIAL_PLIST=$(mktemp)
    xcrun actool "Resources/AppIcon.icon" --compile "$APP/Contents/Resources" \
        --platform macosx --minimum-deployment-target 14.0 --app-icon AppIcon \
        --output-partial-info-plist "$PARTIAL_PLIST" >/dev/null
    rm -f "$PARTIAL_PLIST"
else
    echo "提示: 未找到 actool，使用 AppIcon.icns（无 Liquid Glass 分层效果）"
fi
# SwiftPM resource bundles (e.g. KeyboardShortcuts localizations) resolve from Contents/Resources.
find -H ".build/$CONFIG" -maxdepth 1 -name "*.bundle" ! -name "*Tests*" \
    -exec cp -R {} "$APP/Contents/Resources/" \;

# Ad-hoc signature so macOS treats it as a proper app bundle.
# note: TCC (accessibility) grants are tied to the signature, so a rebuild may need re-approval.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "构建完成: $APP"
echo "运行: open \"$APP\""
