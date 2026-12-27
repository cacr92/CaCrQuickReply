#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Keep the public entry point free of local Xcode UI automation.
exec /usr/bin/python3 -IB Scripts/ui_vm.py "$@"
