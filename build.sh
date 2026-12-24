#!/usr/bin/env bash
# s805-syno-pack 入口。所有逻辑在 scripts/build-main.sh。
set -euo pipefail
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scripts/build-main.sh" "$@"