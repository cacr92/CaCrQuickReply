#!/bin/bash
# Builds the release app and wraps it in a distributable DMG (system hdiutil).
# Usage: Scripts/package.sh
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/swift-workspace.sh ./Scripts/package.sh "$@"

APP="build/CaCrQuickReply.app"
DIST="dist"

./build.sh release

# Name the artifacts from the signed app, not the build host or Sparkle's bundled slices.
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
ARCH=$(xcrun lipo -archs "$APP/Contents/MacOS/CaCrQuickReply")
if [[ "$ARCH" != arm64 ]]; then
    echo "正式安装包要求主程序仅包含 arm64，实际为 $ARCH" >&2
    exit 1
fi
BASE="$DIST/CaCrQuickReply-$VERSION-macOS-$ARCH"
DMG="$BASE.dmg"
ZIP="$BASE.zip"

mkdir -p "$DIST"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

ditto "$APP" "$STAGE/CaCrQuickReply.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
# diskutil is the current tool (hdiutil prints a deprecation warning); fall back
# for macOS releases that predate `diskutil image create`.
if diskutil image create from --format UDZO --volumeName "CaCrQuickReply" "$STAGE" "$DMG" >/dev/null 2>&1; then
    :
else
    hdiutil create -srcfolder "$STAGE" -volname "CaCrQuickReply" -format UDZO "$DMG" >/dev/null
fi

# Sparkle updates ship as a zip so the framework's symlinks and signature survive.
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'dmg=%s\nzip=%s\n' "$DMG" "$ZIP" >> "$GITHUB_OUTPUT"
fi

echo "安装包: $DMG"
echo "更新包: $ZIP"
echo '安装: 双击挂载 DMG，将 CaCrQuickReply 拖入“应用程序”'
