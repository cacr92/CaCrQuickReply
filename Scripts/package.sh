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
diskutil image create from --volumeName "QuickReply" --format UDZO "$STAGE" "$DMG" >/dev/null

echo "安装包: $DMG"
echo "安装: 双击挂载 DMG，将 QuickReply 拖入“应用程序”"
