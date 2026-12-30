#!/bin/bash
# Verify the actual Xcode test manifest before freezing it for the guest.
set -euo pipefail
[[ $# == 1 && -s $1 ]] || exit 2
target=QuickReplyUITests
libraries=$(plutil -extract "$target.TestingEnvironmentVariables.DYLD_INSERT_LIBRARIES" raw -o - "$1")
performance=$(plutil -extract "$target.UITargetAppPerformanceAntipatternCheckerEnabled" raw -o - "$1")
if [[ ":$libraries:" != *"/libMainThreadChecker.dylib:"* || $performance != true ]]; then
    echo "XCUITest 缺少主线程检查或线程性能检查，停止投递。" >&2
    exit 1
fi
echo "XCUITest 主线程检查与线程性能检查已启用。"
