# shellcheck shell=bash
# Source from the repository root with the entry point and its original arguments.
scratch=.build
logs=.build
options=()
if command -v cacr-build >/dev/null; then
    if ! cacr-build active; then
        exec cacr-build run -- "$@"
    fi
    scratch="${CACR_SWIFT_SCRATCH:-$(dirname "$CARGO_TARGET_DIR")/swift-tests}"
    logs="$TMPDIR"
    options=(--scratch-path "$scratch" --jobs "$CARGO_BUILD_JOBS")
    if [[ -n "${CACR_SWIFT_PACKAGE_CACHE:-}" ]]; then
        options+=(--cache-path "$CACR_SWIFT_PACKAGE_CACHE")
    fi
fi
: "${logs:?缺少构建日志目录}"

# Resolve with the same build arguments. SwiftPM's configuration symlinks need not exist.
swift_product_directory() {
    local directory
    directory=$(swift build "$@" --show-bin-path) || return 1
    if [[ -z "$directory" || ! -d "$directory" ]]; then
        echo "未找到 SwiftPM 构建产物目录" >&2
        return 1
    fi
    printf '%s\n' "$directory"
}
