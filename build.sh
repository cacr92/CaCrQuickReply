#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
[[ "$CONFIG" == release || "$CONFIG" == debug ]] || { echo "仅支持 release 或 debug" >&2; exit 2; }
source Scripts/swift-workspace.sh ./build.sh "$@"
SIGN="$(Scripts/setup-signing.sh --check-only)"
if [[ "$CONFIG" == release ]]; then
    export QUICKREPLY_DISTRIBUTION=1
fi
swift build ${options[@]+"${options[@]}"} -c "$CONFIG" --product QuickReply
products=$(swift build ${options[@]+"${options[@]}"} -c "$CONFIG" --show-bin-path)
if [[ -z "$products" || ! -f "$products/QuickReply" || ! -d "$products/Sparkle.framework" ]]; then
    echo "构建目录缺少主程序或 Sparkle.framework" >&2
    exit 1
fi

APP="build/CaCrQuickReply.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
EXECUTABLE="$APP/Contents/MacOS/CaCrQuickReply"
if [[ "$CONFIG" == release ]]; then
    ./Scripts/release-binary.sh "$products/QuickReply" "$EXECUTABLE" build/Symbols
else
    cp "$products/QuickReply" "$EXECUTABLE"
fi
cp "Resources/Info.plist" "$APP/Contents/Info.plist"
# Sparkle compares CFBundleVersion, so derive it from the display version
# (1.2.3 → 1002003): bumping CFBundleShortVersionString is all a release needs.
APP_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
# Limit significant digits before Bash arithmetic can wrap an oversized component.
if [[ ! "$APP_VERSION" =~ ^0*([0-9]{1,3})\.0*([0-9]{1,3})\.0*([0-9]{1,3})$ ]]; then
    echo "错误: CFBundleShortVersionString 必须是三段 0–999 的数字（如 1.9.3），当前为 \"$APP_VERSION\"" >&2
    exit 1
fi
MAJOR=${BASH_REMATCH[1]}
MINOR=${BASH_REMATCH[2]}
PATCH=${BASH_REMATCH[3]}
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
find -H "$products" -maxdepth 1 -name "*.bundle" ! -name "*Tests*" \
    -exec cp -R {} "$APP/Contents/Resources/" \;

# Sparkle is a binaryTarget; the executable finds it via @executable_path/../Frameworks.
mkdir -p "$APP/Contents/Frameworks"
ditto "$products/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"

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
codesign --verify --strict "$APP"

echo "构建完成: $APP"
echo "运行: open \"$APP\""
