#!/bin/bash
# Prepare only the app executable. Sparkle and its nested code keep their original runtime interfaces.
set -euo pipefail
[[ $# == 3 ]] || exit 2
binary=$1
destination=$2
symbols=$3

uuid() {
    xcrun dwarfdump --uuid "$1" | awk '$1 == "UUID:" && $3 == "(arm64)" { print $2 }'
}

[[ "$(xcrun lipo -archs "$binary")" == arm64 ]] || { echo "主程序必须为 arm64" >&2; exit 1; }
id=$(uuid "$binary")
if [[ ! "$id" =~ ^[0-9A-Fa-f-]{36}$ || ! -s "$binary.dSYM/Contents/Resources/DWARF/QuickReply" ||
    "$(uuid "$binary.dSYM")" != "$id" ]]; then
    echo "缺少与主程序匹配的 dSYM" >&2
    exit 1
fi

# Require both obfuscated module names before stripping the only copy destined for the bundle.
if ! xcrun nm -jU "$binary" | awk '/\$s3K7t/ { core=1 } /\$s3X4n/ { app=1 } END { exit !(core && app) }'; then
    echo "主程序缺少 Release 模块混淆标识" >&2
    exit 1
fi
mkdir -p "$symbols/$id"
ditto "$binary.dSYM" "$symbols/$id/QuickReply.dSYM"
[[ "$(uuid "$symbols/$id/QuickReply.dSYM")" == "$id" ]] || exit 1

xcrun strip -o "$destination" "$binary"
# SwiftPM adds the build toolchain's Swift runtime path alongside the system and bundle paths.
toolchain_paths=$(xcrun otool -l "$destination" | awk '
    $1 == "cmd" { rpath = ($2 == "LC_RPATH") }
    rpath && $1 == "path" && /\.xctoolchain\// {
        sub(/^[[:space:]]*path /, "")
        sub(/ \(offset [0-9]+\)$/, "")
        print
    }')
while IFS= read -r path; do
    [[ -z "$path" ]] || xcrun install_name_tool -delete_rpath "$path" "$destination"
done <<< "$toolchain_paths"

if LC_ALL=C grep -aEq -e 'QUICKREPLY_(SUPPORT_DIR|UITEST_)|com\.cacr92\.quickreply\.uitest|UITestPasteTarget|XCTestBundlePath' \
    -e '\.xctoolchain/|/(Volumes|Users)/[^/]+/[^[:cntrl:]]*\.swift' "$destination"; then
    echo "发布程序中残留测试开关或本机构建路径" >&2
    exit 1
else
    [[ $? == 1 ]] || exit 1
fi
if [[ "$(uuid "$destination")" != "$id" ]] ||
    ! xcrun nm -jU "$destination" | awk '/\$s(3K7t|3X4n|10QuickReply|14QuickReplyCore)/ { found=1 } END { exit found }'; then
    echo "发布程序符号未正确剥离" >&2
    exit 1
fi
echo "已验证 arm64 发布程序，调试符号保存在 $symbols/$id/QuickReply.dSYM"
