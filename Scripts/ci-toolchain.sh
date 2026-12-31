#!/bin/bash
# The hosted image contains multiple Xcodes. Scope the selection to this job.
set -euo pipefail
version=27.3
build=27C47
swift_version=6.4.4
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    export DEVELOPER_DIR="/Applications/Xcode_${version}.app/Contents/Developer"
fi

arch=$(uname -m)
xcode=$(xcodebuild -version)
compiler=$(xcrun swiftc --version)
sdk=$(xcrun --sdk macosx --show-sdk-version)
sw_vers
printf '%s\n' "$xcode" "$compiler" "macOS SDK $sdk ($arch)"
if [[ "$arch" != arm64 || "$xcode" != "Xcode $version"$'\n'"Build version $build" ||
    "$compiler" != "Apple Swift version $swift_version "* || "$sdk" != "$version" ]]; then
    echo "构建需要 arm64、Xcode $version ($build)、Swift $swift_version 和 macOS SDK $version" >&2
    exit 1
fi

if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    printf 'DEVELOPER_DIR=%s\n' "$DEVELOPER_DIR" >> "$GITHUB_ENV"
fi
