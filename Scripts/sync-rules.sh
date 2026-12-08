#!/bin/bash
# Regenerates CLAUDE.md and .cursor/rules/project.mdc from AGENTS.md so the
# three rule files cannot drift. Usage: Scripts/sync-rules.sh [--check]
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="AGENTS.md"
CLAUDE="CLAUDE.md"
CURSOR=".cursor/rules/project.mdc"

tmp_claude=$(mktemp)
tmp_cursor=$(mktemp)
trap 'rm -f "$tmp_claude" "$tmp_cursor"' EXIT

{ echo '<!-- 由 Scripts/sync-rules.sh 从 AGENTS.md 生成，请勿直接编辑 -->'; echo; cat "$SRC"; } > "$tmp_claude"

mkdir -p "$(dirname "$CURSOR")"
{
    echo '---'
    echo 'description: QuickReply 项目规则（由 AGENTS.md 同步生成）'
    echo 'alwaysApply: true'
    echo '---'
    echo
    echo '<!-- 由 Scripts/sync-rules.sh 从 AGENTS.md 生成，请勿直接编辑 -->'
    echo
    cat "$SRC"
} > "$tmp_cursor"

if [ "${1:-}" = "--check" ]; then
    if diff -q "$tmp_claude" "$CLAUDE" >/dev/null && diff -q "$tmp_cursor" "$CURSOR" >/dev/null; then
        echo "规则文件一致"
    else
        echo "规则文件不一致，请运行 ./Scripts/sync-rules.sh" >&2
        exit 1
    fi
else
    cp "$tmp_claude" "$CLAUDE"
    cp "$tmp_cursor" "$CURSOR"
    echo "已从 AGENTS.md 生成 CLAUDE.md 与 .cursor/rules/project.mdc"
fi
