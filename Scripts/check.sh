#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Commit gate: strict format check, build, full unit/integration tests.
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
            echo "未知参数：$arg（用法: $0 [--coverage]）" >&2
            exit 2
            ;;
    esac
done

echo "==> swift format lint --strict"
swift format lint --strict --recursive Sources Tests UITests

echo "==> swift build"
swift build

if [ "$COVERAGE" -eq 0 ]; then
    echo "==> swift test"
    swift test
    exit 0
fi

echo "==> swift test --enable-code-coverage"
swift test --enable-code-coverage

BIN=".build/debug/QuickReplyAppTests.xctest/Contents/MacOS/QuickReplyAppTests"
PROFILE=".build/debug/codecov/default.profdata"
if [ ! -x "$BIN" ] || [ ! -f "$PROFILE" ]; then
    echo "找不到覆盖率数据：$BIN / $PROFILE" >&2
    exit 1
fi

xcrun llvm-cov report "$BIN" -instr-profile="$PROFILE" \
    -ignore-filename-regex='(Tests|\.build)/' > .build/coverage.txt
tail -1 .build/coverage.txt

LINE_COVERAGE=$(awk '$1=="TOTAL"{gsub("%","",$10); print $10}' .build/coverage.txt)
MIN_COVERAGE="${MIN_COVERAGE:-65}"
if awk -v actual="$LINE_COVERAGE" -v minimum="$MIN_COVERAGE" 'BEGIN { exit !(actual < minimum) }'; then
    echo "行覆盖率 ${LINE_COVERAGE}% 低于下限 ${MIN_COVERAGE}%" >&2
    exit 1
fi
echo "行覆盖率 ${LINE_COVERAGE}% ≥ 下限 ${MIN_COVERAGE}%"
