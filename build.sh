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
        --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon \
        --output-partial-info-plist "$PARTIAL_PLIST" >/dev/null
    rm -f "$PARTIAL_PLIST"
else
    echo "提示: 未找到 actool，使用 AppIcon.icns（无 Liquid Glass 分层效果）"
fi
# SwiftPM resource bundles (e.g. KeyboardShortcuts localizations) resolve from Contents/Resources.
find -H ".build/$CONFIG" -maxdepth 1 -name "*.bundle" ! -name "*Tests*" \
    -exec cp -R {} "$APP/Contents/Resources/" \;

# Sign with the fixed self-signed identity so TCC (accessibility) grants survive
# rebuilds; an ad-hoc signature changes cdhash every build and invalidates them.
# Setup: Scripts/setup-signing.sh
SIGN_IDENTITY="QuickReply Self-Signed"
if security find-certificate -c "$SIGN_IDENTITY" >/dev/null 2>&1; then
    codesign --force --deep --sign "$SIGN_IDENTITY" "$APP" >/dev/null
else
    echo "提示: 未找到签名证书，回退 ad-hoc（重建后需重新授权）。运行 Scripts/setup-signing.sh 创建。"
    codesign --force --deep --sign - "$APP" >/dev/null
fi

echo "构建完成: $APP"
echo "运行: open \"$APP\""
