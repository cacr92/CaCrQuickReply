#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Host gate: format, build, and all isolated SwiftPM suites. Never drive a desktop here.
# --coverage also writes coverage.txt to the job log directory and fails below MIN_COVERAGE
# (line coverage, default 65; override with MIN_COVERAGE=70 ./Scripts/check.sh --coverage).
COVERAGE=0
diagnostic=""
modes=(static asan tsan actors malloc zombies guard-malloc leaks performance)
usage() {
    echo "用法: $0 [--coverage | --diagnostic 模式]"
    echo "诊断模式: all ${modes[*]} strict profile"
}
case "${1:-}" in
    "") [[ $# == 0 ]] || exit 2 ;;
    -h|--help) usage; exit 0 ;;
    --coverage) [[ $# == 1 ]] || exit 2; COVERAGE=1 ;;
    --diagnostic)
        [[ $# == 2 && -n $2 ]] || { usage >&2; exit 2; }
        diagnostic=$2
        if [[ "$diagnostic" == all ]]; then
            failed=()
            for mode in "${modes[@]}"; do
                ./Scripts/check.sh --diagnostic "$mode" || failed+=("$mode")
            done
            if (( ${#failed[@]} )); then
                echo "未通过的诊断: ${failed[*]}" >&2
                exit 1
            fi
            exit 0
        fi
        case "$diagnostic" in
            static|asan|tsan|actors|strict|malloc|zombies|guard-malloc|leaks|performance|profile) ;;
            *) usage >&2; exit 2 ;;
        esac
        ;;
    *) usage >&2; exit 2 ;;
esac

scratch=.build
logs=.build
options=()
if command -v cacr-build >/dev/null; then
    if ! cacr-build active; then
        exec cacr-build run -- ./Scripts/check.sh "$@"
    fi
    scratch="${CACR_SWIFT_SCRATCH:-$(dirname "$CARGO_TARGET_DIR")/swift-tests}"
    logs="$TMPDIR"
    options=(--scratch-path "$scratch" --jobs "$CARGO_BUILD_JOBS")
    if [[ -n "${CACR_SWIFT_PACKAGE_CACHE:-}" ]]; then
        options+=(--cache-path "$CACR_SWIFT_PACKAGE_CACHE")
    fi
fi
echo "==> swift format lint --strict"
swift format lint --strict --recursive Sources Tests UITests

TEST_LOG="$logs/test.log"

# SwiftPM can return zero after a partial run. Never reuse an earlier report.
run_tests() {
    local reports
    reports=$(mktemp -d "$logs/swift-results.XXXXXXXX")
    echo "==> swift test $*"
    swift test ${options[@]+"${options[@]}"} "$@" --xunit-output "$reports/results.xml" 2>&1 | tee "$TEST_LOG"
    if grep -qE '✘|Some test targets reported failures|[Tt]est .* skipped' "$TEST_LOG"; then
        echo "测试失败：Swift Testing 报告了失败用例（日志：${TEST_LOG}）" >&2
        return 1
    fi
    swift package --scratch-path "$scratch" dump-package > "$reports/manifest.json"
    # Discovery also loads the bundles and needs the same sanitizer runtime.
    LLVM_PROFILE_FILE="$reports/discovery-%p.profraw" \
        swift test ${options[@]+"${options[@]}"} "$@" list --skip-build > "$reports/tests.txt"
    /usr/bin/python3 -IB Scripts/swift-results.py "$reports" "$TEST_LOG"
}

if [[ -n "$diagnostic" ]]; then
    mkdir -p "$logs"
    TEST_LOG="$logs/$diagnostic.log"
    options+=(--disable-automatic-resolution)
    source Scripts/diagnostics.sh
    run_diagnostic "$diagnostic"
    exit 0
fi

echo "==> swift build"
# Match swift test's instrumentation to avoid compiling the entire dependency graph twice.
if [ "$COVERAGE" -eq 1 ]; then
    swift build ${options[@]+"${options[@]}"} --enable-code-coverage
else
    swift build ${options[@]+"${options[@]}"}
fi

if [ "$COVERAGE" -eq 0 ]; then
    run_tests --disable-xctest
    exit 0
fi

run_tests --disable-xctest --enable-code-coverage

BIN="$scratch/debug/QuickReplyAppTests.xctest/Contents/MacOS/QuickReplyAppTests"
PROFILE="$scratch/debug/codecov/default.profdata"
# SwiftPM merges the profiles of all test bundles. Report every corresponding binary.
COVERAGE_OBJECTS=()
for bundle in "$scratch"/debug/*.xctest; do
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
    -ignore-filename-regex='(Tests|\.build|swift-tests|swift-build)/' > "$logs/coverage.txt"
echo "覆盖率报告 $logs/coverage.txt"
tail -1 "$logs/coverage.txt"

LINE_COVERAGE=$(awk '$1=="TOTAL"{gsub("%","",$10); print $10}' "$logs/coverage.txt")
MIN_COVERAGE="${MIN_COVERAGE:-65}"
if awk -v actual="$LINE_COVERAGE" -v minimum="$MIN_COVERAGE" 'BEGIN { exit !(actual < minimum) }'; then
    echo "行覆盖率 ${LINE_COVERAGE}% 低于下限 ${MIN_COVERAGE}%" >&2
    exit 1
fi
echo "行覆盖率 ${LINE_COVERAGE}% ≥ 下限 ${MIN_COVERAGE}%"
