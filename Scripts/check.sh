#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Host gate: format, build, and all isolated SwiftPM suites. Never drive a desktop here.
# --coverage also writes .build/coverage.txt and fails below MIN_COVERAGE
# (line coverage, default 65; override with MIN_COVERAGE=70 ./Scripts/check.sh --coverage).
COVERAGE=0
for arg in "$@"; do
    case "$arg" in
        --coverage) COVERAGE=1 ;;
        -h|--help)
            echo "用法: $0 [--coverage]"
            exit 0
            ;;
        *)
            echo "未知参数：${arg}（用法: $0 [--coverage]）" >&2
            exit 2
            ;;
    esac
done

echo "==> swift format lint --strict"
swift format lint --strict --recursive Sources Tests UITests

echo "==> swift build"
# Match swift test's instrumentation to avoid compiling the entire dependency graph twice.
if [ "$COVERAGE" -eq 1 ]; then
    swift build --enable-code-coverage
else
    swift build
fi

TEST_LOG=".build/test.log"

# SwiftPM 6.4 在 Swift Testing 目标失败或运行被截断时仍可能以 0 退出，
# 因此除退出码外还要检查失败标记与每个测试包是否都输出了最终汇总。
run_tests() {
    echo "==> swift test $*"
    set +e
    swift test "$@" 2>&1 | tee "$TEST_LOG"
    local status=${PIPESTATUS[0]}
    set -e
    if [ "$status" -ne 0 ]; then
        return "$status"
    fi
    if grep -qE '✘|Some test targets reported failures' "$TEST_LOG"; then
        echo "测试失败：Swift Testing 报告了失败用例（日志：${TEST_LOG}）" >&2
        return 1
    fi
    local bundles runs
    bundles=$(find -L .build/debug -maxdepth 1 -name '*.xctest' | wc -l | tr -d ' ')
    runs=$(grep -c 'Test run with' "$TEST_LOG" || true)
    if [ "$bundles" -gt 0 ] && [ "$runs" -lt "$bundles" ]; then
        echo "测试未完整运行：${runs}/${bundles} 个测试目标输出了结果（日志：${TEST_LOG}）" >&2
        return 1
    fi
}

if [ "$COVERAGE" -eq 0 ]; then
    run_tests
    exit 0
fi

run_tests --enable-code-coverage

BIN=".build/debug/QuickReplyAppTests.xctest/Contents/MacOS/QuickReplyAppTests"
PROFILE=".build/debug/codecov/default.profdata"
# Core and app tests are separate bundles sharing one profile; without the
# extra objects the gate would silently ignore QuickReplyCore's coverage.
COVERAGE_OBJECTS=()
for bundle in .build/debug/*.xctest; do
    name=$(basename "$bundle" .xctest)
    executable="$bundle/Contents/MacOS/$name"
    if [ "$executable" != "$BIN" ] && [ -x "$executable" ]; then
        COVERAGE_OBJECTS+=(-object "$executable")
    fi
done
if [ ! -x "$BIN" ] || [ ! -f "$PROFILE" ]; then
    echo "找不到覆盖率数据：$BIN / $PROFILE" >&2
    exit 1
fi

xcrun llvm-cov report "$BIN" ${COVERAGE_OBJECTS[@]+"${COVERAGE_OBJECTS[@]}"} \
    -instr-profile="$PROFILE" \
    -ignore-filename-regex='(Tests|\.build)/' > .build/coverage.txt
tail -1 .build/coverage.txt

LINE_COVERAGE=$(awk '$1=="TOTAL"{gsub("%","",$10); print $10}' .build/coverage.txt)
MIN_COVERAGE="${MIN_COVERAGE:-65}"
if awk -v actual="$LINE_COVERAGE" -v minimum="$MIN_COVERAGE" 'BEGIN { exit !(actual < minimum) }'; then
    echo "行覆盖率 ${LINE_COVERAGE}% 低于下限 ${MIN_COVERAGE}%" >&2
    exit 1
fi
echo "行覆盖率 ${LINE_COVERAGE}% ≥ 下限 ${MIN_COVERAGE}%"
