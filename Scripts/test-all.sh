#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" != 0 ]]; then
    echo "用法: ./Scripts/test-all.sh（全量检查）。指定 UI 用例请用 ./Scripts/ui-test.sh 用例名。" >&2
    exit 2
fi
./Scripts/check.sh --coverage
exec ./Scripts/ui-test.sh
