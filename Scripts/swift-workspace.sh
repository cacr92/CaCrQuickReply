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
