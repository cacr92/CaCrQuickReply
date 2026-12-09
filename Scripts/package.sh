#!/bin/bash
# Builds the release app and wraps it in a distributable DMG (system hdiutil).
# Usage: Scripts/package.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/QuickReply.app"
DIST="dist"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)

./build.sh release

mkdir -p "$DIST"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

ditto "$APP" "$STAGE/QuickReply.app"
ln -s /Applications "$STAGE/Applications"

DMG="$DIST/QuickReply-$VERSION.dmg"
rm -f "$DMG"
# hdiutil still accepts a folder source on every macOS the project supports;
# diskutil image create from <folder> only exists on newer releases.
hdiutil create -srcfolder "$STAGE" -volname "QuickReply" -format UDZO "$DMG" >/dev/null

# Sparkle updates ship as a zip so the framework's symlinks and signature survive.
ZIP="$DIST/QuickReply-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "安装包: $DMG"
echo "更新包: $ZIP"
echo "安装: 双击挂载 DMG，将 QuickReply 拖入“应用程序”"
