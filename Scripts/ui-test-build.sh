#!/bin/bash
# 只构建隔离应用，测试会话由 ui_vm 在释放宿主机构建锁后提交。
set -euo pipefail
cd "$(dirname "$0")/.."
cacr-build active
[[ "$TMPDIR" == /Volumes/data/CaCrBuild/tmp/* ]] || exit 2
exec 3>&1 1>&2
work="$TMPDIR/project"
package="$TMPDIR/inputs"
mkdir -p "$package/Scripts" "$work/Scripts" "$work/UITests"
cp Package.swift Package.resolved "$work/"
cp UITests/project.yml UITests/UITestApp-Info.plist "$work/UITests/"
cp Scripts/check-ui-dependencies.rb Scripts/check-ui-diagnostics.sh Scripts/ui_packages.py "$work/Scripts/"
cp Scripts/ui-test-guest.sh Scripts/setup-signing.sh Scripts/ui-results.py "$package/Scripts/"
find Sources UITests/Tests UITests/Support -type f -name '*.swift' -print0 |
    COPYFILE_DISABLE=1 /usr/bin/tar --null -cf - -T - | /usr/bin/tar -xf - -C "$work"
cd "$work"
ruby Scripts/check-ui-dependencies.rb
XCODEGEN=${XCODEGEN:-$(command -v xcodegen || echo "$HOME/.local/tools/XcodeGen/.build/release/xcodegen")}
"$XCODEGEN" generate --spec UITests/project.yml
lock=UITests/QuickReplyUITest.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$lock"
cp Package.resolved "$lock/"
cache="$(dirname "$CARGO_TARGET_DIR")/QuickReplyUI"
mkdir -p "$cache"
export GIT_TERMINAL_PROMPT=0 GIT_HTTP_LOW_SPEED_LIMIT=512 GIT_HTTP_LOW_SPEED_TIME=60
/usr/bin/python3 -IB Scripts/ui_packages.py
derived="$TMPDIR/DerivedData"
xcodebuild build-for-testing -project UITests/QuickReplyUITest.xcodeproj -scheme QuickReplyUITest \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" -jobs "$CARGO_BUILD_JOBS" \
    -packageCachePath "$cache" -clonedSourcePackagesDirPath "$cache/SourcePackages" \
    -scmProvider system -disableAutomaticPackageResolution -skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile \
    -resultBundlePath "$TMPDIR/build.xcresult" -quiet CODE_SIGN_IDENTITY=-
xcrun xcresulttool get build-results --path "$TMPDIR/build.xcresult" > "$TMPDIR/build.json"
xcrun xcresulttool get log --type build --path "$TMPDIR/build.xcresult" > "$TMPDIR/build-log.json"
test -s "$TMPDIR/build-log.json"
cd "$derived/Build/Products"
runs=(*.xctestrun)
[[ ${#runs[@]} == 1 && -s "${runs[0]}" ]]
codesign --verify --strict Debug/QuickReplyUITestApp.app
codesign --verify --strict Debug/QuickReplyUITests-Runner.app
cp "${runs[0]}" tests.xctestrun
"$work/Scripts/check-ui-diagnostics.sh" tests.xctestrun
COPYFILE_DISABLE=1 tar -czf "$package/tests.tgz" tests.xctestrun Debug/QuickReplyUITestApp.app Debug/QuickReplyUITests-Runner.app
cd "$package"
shasum -a 256 tests.tgz Scripts/ui-test-guest.sh Scripts/setup-signing.sh Scripts/ui-results.py > tests.sha256
printf '%s\n' "$package" >&3
