#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
swift build -c "$CONFIG"

APP="build/CaCrQuickReply.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/$CONFIG/QuickReply" "$APP/Contents/MacOS/CaCrQuickReply"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"
# Sparkle compares CFBundleVersion, so derive it from the display version
# (1.2.3 → 1002003): bumping CFBundleShortVersionString is all a release needs.
APP_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
IFS=. read -r MAJOR MINOR PATCH <<< "$APP_VERSION"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((10#$MAJOR * 1000000 + 10#$MINOR * 1000 + 10#$PATCH))" \
    "$APP/Contents/Info.plist"
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Compile the layered Liquid Glass icon (macOS 26+); AppIcon.icns is the fallback.
# Xcode versions whose actool rejects .icon must not abort the build.
if xcrun --find actool >/dev/null 2>&1; then
    PARTIAL_PLIST=$(mktemp)
    if ! xcrun actool "Resources/AppIcon.icon" --compile "$APP/Contents/Resources" \
        --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon \
        --output-partial-info-plist "$PARTIAL_PLIST" >/dev/null 2>&1; then
        echo "提示: actool 无法编译 AppIcon.icon，使用 AppIcon.icns（无 Liquid Glass 分层效果）"
    fi
    rm -f "$PARTIAL_PLIST"
else
    echo "提示: 未找到 actool，使用 AppIcon.icns（无 Liquid Glass 分层效果）"
fi
# SwiftPM resource bundles (e.g. KeyboardShortcuts localizations) resolve from Contents/Resources.
find -H ".build/$CONFIG" -maxdepth 1 -name "*.bundle" ! -name "*Tests*" \
    -exec cp -R {} "$APP/Contents/Resources/" \;

# Sparkle is a binaryTarget; the executable finds it via @loader_path/../Frameworks.
mkdir -p "$APP/Contents/Frameworks"
ditto ".build/$CONFIG/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"

# Sign with the fixed self-signed identity so TCC (accessibility) grants survive
# rebuilds; an ad-hoc signature changes cdhash every build and invalidates them.
# Setup: Scripts/setup-signing.sh
SIGN_IDENTITY="QuickReply Self-Signed"
if security find-certificate -c "$SIGN_IDENTITY" >/dev/null 2>&1; then
    SIGN="$SIGN_IDENTITY"
elif [ "${CI:-}" = "true" ] || [ "${REQUIRE_SIGNING:-0}" = "1" ]; then
    echo "错误: 要求签名但未找到证书 $SIGN_IDENTITY，拒绝回退 ad-hoc。运行 Scripts/setup-signing.sh 创建。" >&2
    exit 1
else
    echo "提示: 未找到签名证书，回退 ad-hoc（重建后需重新授权）。运行 Scripts/setup-signing.sh 创建。"
    SIGN="-"
fi

# Sparkle ships pre-signed with its own identity; re-sign nested code innermost
# first so the bundle seals validate (--deep is unreliable for this layout).
# Preserve entitlements/identifiers: the XPC services rely on them.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for nested in "$SPARKLE/XPCServices/Downloader.xpc" "$SPARKLE/XPCServices/Installer.xpc" \
    "$SPARKLE/Updater.app" "$SPARKLE/Autoupdate"; do
    codesign --force --preserve-metadata=entitlements,identifier,requirements,flags \
        --sign "$SIGN" "$nested" >/dev/null
done
codesign --force --sign "$SIGN" "$APP/Contents/Frameworks/Sparkle.framework" >/dev/null
codesign --force --sign "$SIGN" "$APP" >/dev/null

echo "构建完成: $APP"
echo "运行: open \"$APP\""
