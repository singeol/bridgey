#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p macos/.build/interop
out=macos/.build/interop/transfer.csv
: > "$out"
BRIDGEY_BENCHMARK=1 ./ci/test-interop.sh "$@"
test "$(wc -l < "$out" | tr -d ' ')" = 30
echo "Five verified samples per direction and profile in $out"
