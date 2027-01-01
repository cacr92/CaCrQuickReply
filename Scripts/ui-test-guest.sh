#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export LANG=en_US.UTF-8
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
if [[ ${MACOS_TEST_PROJECT:-} != cacrquickreply || ${MACOS_TEST_RUNNER:-} != macos-test-runner ||
    ${MACOS_TEST_RESULTS:-} != "$PWD/results" ]] ||
    ! [[ "$(/usr/sbin/sysctl -n hw.model)" =~ ^VirtualMac[0-9]+,[0-9]+$ ]] ||
    ! [[ "$(pwd -P)" =~ ^/private/tmp/macos-tests\.cacrquickreply\.[a-zA-Z0-9]+$ ]]; then
    echo "拒绝在共享测试虚拟机的独立运行目录之外启动 UI 测试。" >&2
    exit 2
fi

RESULTS="$PWD/results"
mkdir -p "$RESULTS"
exec > >(tee "$RESULTS/guest.log") 2>&1
echo "==> $(sw_vers -productVersion)  $(/usr/sbin/sysctl -n hw.model)"
xcodebuild -version
shasum -a 256 -c tests.sha256
tar -xzf tests.tgz
# A login keychain can block codesign on an interactive prompt after a reboot.
# Use only the guest's own signing key in a fresh build keychain, as in release CI.
KEYCHAIN="$PWD/ui-signing.keychain-db"
KEYCHAIN_PASSWORD="$(openssl rand -hex 24)"
ORIGINAL=()
while IFS='"' read -r _ path _; do
    if [[ -n "$path" ]]; then ORIGINAL+=("$path"); fi
done < <(security list-keychains -d user)
[[ ${#ORIGINAL[@]} -gt 0 ]] || exit 2
cleanup_keychain() {
    security list-keychains -d user -s "${ORIGINAL[@]}"
    security delete-keychain "$KEYCHAIN"
}
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
trap cleanup_keychain EXIT
security list-keychains -d user -s "$KEYCHAIN"
security set-keychain-settings -lut 4500 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
./Scripts/setup-signing.sh --ui-keychain
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
unset KEYCHAIN_PASSWORD
# 客户机只给已编译的测试包换用自己的稳定身份，不转移宿主机私钥。
APP="$PWD/Debug/QuickReplyUITestApp.app"
RUNNER="$PWD/Debug/QuickReplyUITests-Runner.app"
sign_bundle() {
    local bundle="$1"
    codesign --verify --strict "$bundle"
    codesign --force --timestamp=none --keychain "$KEYCHAIN" --sign "QuickReply Self-Signed" \
        --preserve-metadata=identifier,entitlements,flags "$bundle"
    codesign --verify --strict "$bundle"
}
# Verify private-key access on a disposable copy before changing either test bundle.
(
    probe=$(mktemp -d "$PWD/signing-probe.XXXXXX")
    trap 'rm -rf "$probe"' EXIT
    ditto "$APP" "$probe/Trial.app"
    sign_bundle "$probe/Trial.app"
)
echo "客户机测试应用副本试签和校验通过。"
sign_bundle "$APP"
sign_bundle "$RUNNER"
ONLY_TESTING=()
for arg in "$@"; do
    [[ "$arg" =~ ^QuickReplyUITests/QuickReplyUITests/test[A-Za-z0-9_]+$ ]] || exit 2
    ONLY_TESTING+=("-only-testing:$arg")
done

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister

# Stale duplicate registrations of the same bundle id make testmanagerd fail to
# launch the app ("does not have a process ID"); pin it to the fresh build.
"$LSREGISTER" -f "$APP"

# macOS 27 + Xcode 27 has a transient XCUITest launch wedge; only that case is
# retried. Real test failures must fail immediately, not be masked by a rerun.
run_ui_tests() {
    xcodebuild test-without-building \
        -xctestrun "$PWD/tests.xctestrun" \
        -destination 'platform=macOS,arch=arm64,variant=macos' \
        -resultBundlePath "$BUNDLE" \
        -parallel-testing-enabled NO \
        -test-timeouts-enabled YES \
        -default-test-execution-time-allowance 120 \
        ${ONLY_TESTING[@]+"${ONLY_TESTING[@]}"} \
        2>&1 | tee "$LOG"
}

LAUNCH_WEDGE='does not have a process ID|test runner failed to launch|failed to (start|launch) (the )?(test runner|application)|timed out while waiting for .*([Ll]aunch|[Rr]unner)'
TEST_FAILURE='XCTAssert|XCTFail|recorded an issue|Test Case .* (started|passed|failed|skipped)|not authorized|accessibility permission'

for attempt in 1 2; do
    BUNDLE="$RESULTS/tests-$attempt.xcresult"
    LOG="$RESULTS/run-$attempt.log"
    status=0
    run_ui_tests || status=$?
    if [[ -d "$BUNDLE" ]]; then
        xcrun xcresulttool get test-results tests --path "$BUNDLE" > "$RESULTS/attempt-$attempt.json" &&
            cp "$RESULTS/attempt-$attempt.json" "$RESULTS/tests.json"
        if [[ "$status" != 0 ]]; then
            xcrun xcresulttool export attachments --only-failures --path "$BUNDLE" \
                --output-path "$RESULTS/failures-$attempt" || echo "附件导出失败，保留原始 xcresult。"
        fi
        # AppKit may only warn on stderr. Keep that evidence even after a failure or a launch retry.
        diagnostics="$PWD/diagnostics-$attempt"
        if ! xcrun xcresulttool export diagnostics --path "$BUNDLE" --output-path "$diagnostics" ||
            ! cat "$diagnostics"/*/*/*/StandardOutputAndStandardError-com.cacr92.quickreply.uitest.txt \
                "$diagnostics"/*/*/*/StandardOutputAndStandardError.txt > "$RESULTS/console-$attempt.log"; then
            echo "未能完整导出应用和 Runner 控制台，保留原始 xcresult。" >&2
            if [[ "$status" == 0 ]]; then exit 1; fi
        fi
    fi
    if [[ "$status" == 0 ]]; then
        test -s "$RESULTS/tests.json"
        test -s "$RESULTS/console-$attempt.log"
        exit 0
    fi
    if [[ "$attempt" == 1 ]] && grep -Eqi "$LAUNCH_WEDGE" "$LOG" &&
        ! grep -Eqi "$TEST_FAILURE" "$LOG" && [[ -s "$RESULTS/tests.json" ]] &&
        /usr/bin/python3 -IB Scripts/ui-results.py --no-case-started "$RESULTS/attempt-1.json"; then
        echo "检测到 XCUITest 启动卡死，自动重试一次…"
        rm -f "$RESULTS/tests.json"
        "$LSREGISTER" -u "$APP" 2>/dev/null || true
        "$LSREGISTER" -f "$APP"
        continue
    fi
    exit "$status"
done
