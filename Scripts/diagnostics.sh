# shellcheck shell=bash
# Sourced by check.sh after the scheduler sets the worktree's build and log paths.
: "${scratch:?}" "${logs:?}"
declare -a options

run_static_checks() {
    swiftlint lint --strict --no-cache --quiet --config .swiftlint.yml Sources Tests UITests
    shellcheck -x --severity=warning build.sh Scripts/*.sh
    actionlint -config-file .github/actionlint.yaml .github/workflows/*.yml
    plutil -lint Resources/Info.plist UITests/UITestApp-Info.plist
    ruby Scripts/check-ui-dependencies.rb
    /usr/bin/python3 -B Scripts/test_macos_test_vm.py
}

check_sanitizer() {
    local runtime="$1" target executable libraries products
    shift
    products=$(swift_product_directory "${options[@]}" --build-tests "$@")
    for target in QuickReplyCoreTests QuickReplyAppTests QuickReplyMenuTests; do
        executable="$products/$target.xctest/Contents/MacOS/$target"
        libraries=$(otool -L "$executable")
        if [[ "$libraries" != *"libclang_rt.${runtime}_osx_dynamic.dylib"* ]]; then
            echo "$target 缺少 $runtime 运行库" >&2
            exit 1
        fi
        echo "$target 已链接 $runtime"
    done
}

# Run a standalone executable so Instruments can start it without attaching to a developer tool.
run_benchmarks() {
    local mode="$1" trace libraries binary
    local build=("${options[@]}" --configuration release --product QuickReplyBenchmarks)
    swift build "${build[@]}"
    binary="$(swift_product_directory "${build[@]}")/QuickReplyBenchmarks"
    [[ "$(xcrun lipo -archs "$binary")" == arm64 ]] || { echo "性能测试需要原生 arm64" >&2; exit 1; }
    libraries=$(otool -L "$binary")
    [[ "$libraries" != *libclang_rt.* ]] || { echo "性能测试包含诊断运行库" >&2; exit 1; }
    if [[ "$mode" == profile ]]; then
        trace=$(mktemp -d "$logs/profile.XXXXXXXX")
        TEST_LOG="$trace/output.txt"
        echo "分析记录 $trace"
        if ! xcrun xctrace record --no-prompt --time-limit 25s --template 'Time Profiler' \
            --output "$trace/search.trace" --target-stdout "$TEST_LOG" --launch -- "$binary"; then
            echo "Time Profiler 未完成，不能用这份记录判断性能。" >&2
            return 1
        fi
        xcrun xctrace toc --input "$trace/search.trace" > "$trace/contents.txt"
        grep -q 'Time Profiler' "$trace/contents.txt"
    else
        "$binary" 2>&1 | tee "$TEST_LOG"
    fi
    grep -q '^BENCHMARK search-1000 samples=30 ' "$TEST_LOG"
    grep -q '^BENCHMARK expand-200 samples=30 ' "$TEST_LOG"
}

# Scope allocator diagnostics to the isolated test helper, never the compiler or the host desktop.
run_instrument() {
    local mode="$1" target=QuickReplyCoreTests filter=PhraseQueriesTests
    local helper binary developer
    developer="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer"
    local build=("${options[@]}" --build-tests)
    if [[ "$mode" == leaks ]]; then
        # The leaks launcher does not forward the helper's DYLD variables.
        build+=(-Xlinker -rpath -Xlinker "$developer/Library/Frameworks" -Xlinker -rpath -Xlinker "$developer/usr/lib")
    elif [[ "$mode" == zombies ]]; then
        target=QuickReplyAppTests
        filter='MenuAndStatusBarTests|MemoryTests'
    fi
    swift build "${build[@]}"
    helper="$(dirname "$(xcrun --find swiftc)")/../libexec/swift/pm/swiftpm-testing-helper"
    binary="$(swift_product_directory "${build[@]}")/$target.xctest/Contents/MacOS/$target"
    [[ -x "$helper" && -f "$binary" ]] || { echo "缺少 Swift Testing 运行器或测试包" >&2; exit 1; }
    local paths=("DYLD_FRAMEWORK_PATH=$developer/Library/Frameworks" "DYLD_LIBRARY_PATH=$developer/usr/lib")
    local runner=("$helper" --test-bundle-path "$binary" --filter "$filter" "$binary" --testing-library swift-testing)
    case "$mode" in
        guard-malloc)
            env "${paths[@]}" DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib "${runner[@]}" 2>&1 | tee "$TEST_LOG"
            grep -q 'GuardMalloc' "$TEST_LOG" ;;
        leaks)
            "$(xcrun --find leaks)" --noContent --atExit -- "${runner[@]}" 2>&1 | tee "$TEST_LOG"
            grep -Eq ': 0 leaks for 0 total leaked bytes' "$TEST_LOG" ;;
        zombies)
            env "${paths[@]}" NSZombieEnabled=YES "${runner[@]}" 2>&1 | tee "$TEST_LOG" ;;
    esac
    grep -Eq 'Test run with [1-9][0-9]* tests? in [1-9][0-9]* suites? passed' "$TEST_LOG"
    if [[ "$mode" == zombies ]]; then
        grep -q 'Suite MemoryTests passed' "$TEST_LOG"
        grep -q 'Suite MenuAndStatusBarTests passed' "$TEST_LOG"
    else
        grep -q "Suite $filter passed" "$TEST_LOG"
    fi
}

run_diagnostic() {
    local mode="$1"
    echo "==> 诊断 $mode"
    case "$mode" in
        static) run_static_checks; return ;;
        asan|tsan)
            local sanitizer=address
            if [[ "$mode" == asan ]]; then
                ASAN_OPTIONS=halt_on_error=1 run_tests --disable-xctest --sanitize "$sanitizer"
            else
                sanitizer=thread
                TSAN_OPTIONS=halt_on_error=1 run_tests --disable-xctest --sanitize "$sanitizer"
            fi
            check_sanitizer "$mode" --sanitize "$sanitizer" ;;
        actors|strict)
            local flags=(-Xswiftc -enable-actor-data-race-checks -Xswiftc -enforce-exclusivity=checked)
            if [[ "$mode" == strict ]]; then flags+=(-Xswiftc -strict-concurrency=complete); fi
            run_tests --disable-xctest "${flags[@]}" ;;
        malloc)
            swift build "${options[@]}" --build-tests
            MallocScribble=1 MallocPreScribble=1 MallocGuardEdges=1 run_tests --skip-build --disable-xctest ;;
        performance|profile) run_benchmarks "$mode" ;;
        *) run_instrument "$mode" ;;
    esac
    if grep -Eq '✘|[Tt]est .* skipped|[Ss]anitizer:|interceptors not installed|Main Thread Checker:|message sent to deallocated instance|malloc: \*\*\* error|warning:|error:' "$TEST_LOG"; then
        echo "诊断未通过，查看 $TEST_LOG" >&2
        exit 1
    fi
    echo "诊断通过 ${mode}，日志 $TEST_LOG"
}
