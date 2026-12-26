#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Optional filters: run only the tests covering the current change, e.g.
#   ./Scripts/ui-test.sh testPeekFavoriteFilterShowsFavoritesOnly
#   ./Scripts/ui-test.sh QuickReplyUITests/testManagerBatchFavoriteAndDelete
# Without arguments the whole suite runs (commit/release gate).
# -only-testing needs target/class/method; the target is added automatically.
ONLY_TESTING=()
for arg in "$@"; do
    case "$arg" in
        */*/*) ONLY_TESTING+=("-only-testing:$arg") ;;
        */*) ONLY_TESTING+=("-only-testing:QuickReplyUITests/$arg") ;;
        *) ONLY_TESTING+=("-only-testing:QuickReplyUITests/QuickReplyUITests/$arg") ;;
    esac
done

# XcodeGen is a dev-time generator only; the Xcode project is never committed.
XCODEGEN="${XCODEGEN:-}"
if [ -z "$XCODEGEN" ]; then
    if command -v xcodegen >/dev/null 2>&1; then
        XCODEGEN="$(command -v xcodegen)"
    elif [ -x "$HOME/.local/tools/XcodeGen/.build/release/xcodegen" ]; then
        XCODEGEN="$HOME/.local/tools/XcodeGen/.build/release/xcodegen"
    else
        echo "需要 XcodeGen：brew install xcodegen" >&2
        exit 1
    fi
fi

ruby Scripts/check-ui-dependencies.rb

# Generate beside the spec: Xcode resolves a local package path relative to the
# .xcodeproj, so ".." must mean the repo root. The .xcodeproj itself is gitignored.
"$XCODEGEN" generate --spec UITests/project.yml

# Build products stay on the internal disk: launching the test app from this
# repo's external volume intermittently stalls dyld and wedges the run.
# A fresh directory per run keeps parallel worktrees from sharing build state;
# it is removed on success and kept (with its log) on failure for diagnosis.
UI_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/quickreply-uitest.XXXXXX")"
LOG="$UI_WORK_DIR/run.log"
cleanup() {
    status=$?
    if [ "$status" -ne 0 ]; then
        echo "UI 测试失败（退出码 ${status}），构建产物与日志保留在：$UI_WORK_DIR" >&2
        return
    fi
    rm -rf "$UI_WORK_DIR"
}
trap cleanup EXIT

DERIVED="$UI_WORK_DIR/DerivedData"
APP="$DERIVED/Build/Products/Debug/QuickReplyUITestApp.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister

xcodebuild build-for-testing \
    -project UITests/QuickReplyUITest.xcodeproj \
    -scheme QuickReplyUITest \
    -destination 'platform=macOS' \
    -derivedDataPath "$DERIVED" \
    -quiet

# Stale duplicate registrations of the same bundle id make testmanagerd fail to
# launch the app ("does not have a process ID"); pin it to the fresh build.
"$LSREGISTER" -f "$APP"

# macOS 27 + Xcode 27 has a transient XCUITest launch wedge; only that case is
# retried. Real test failures must fail immediately, not be masked by a rerun.
run_ui_tests() {
    xcodebuild test-without-building \
        -project UITests/QuickReplyUITest.xcodeproj \
        -scheme QuickReplyUITest \
        -destination 'platform=macOS' \
        -derivedDataPath "$DERIVED" \
        -test-timeouts-enabled YES \
        -default-test-execution-time-allowance 120 \
        ${ONLY_TESTING[@]+"${ONLY_TESTING[@]}"} \
        -quiet 2>&1 | tee "$LOG"
    return "${PIPESTATUS[0]}"
}

LAUNCH_WEDGE='Failed to launch|does not have a process ID|test runner failed to launch|Failed to start test runner|timed out while waiting for'

for attempt in 1 2; do
    if run_ui_tests; then
        exit 0
    fi
    if [ "$attempt" -eq 1 ] && grep -Eqi "$LAUNCH_WEDGE" "$LOG"; then
        echo "检测到 XCUITest 启动卡死，自动重试一次…" >&2
        "$LSREGISTER" -u "$APP" 2>/dev/null || true
        "$LSREGISTER" -f "$APP"
        continue
    fi
    exit 1
done
exit 1
