#!/bin/bash
set -euo pipefail
BREEZE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export CLANG_MODULE_CACHE_PATH="$BREEZE_ROOT/desktop/.build/clang-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$BREEZE_ROOT/desktop/.build/spm-cache" "$BREEZE_ROOT/desktop/test-results"
BREEZE_SWIFT_BIN="$(dirname "$(xcrun --find swift)")"
BREEZE_TEST_PLUGIN="$BREEZE_SWIFT_BIN/../lib/swift/host/plugins/testing/libTestingMacros.dylib"
BREEZE_TEST_FLAGS=()
if [[ -f "$BREEZE_TEST_PLUGIN" ]]; then
    BREEZE_TEST_FLAGS=(-Xswiftc -load-plugin-library -Xswiftc "$BREEZE_TEST_PLUGIN")
fi
swift test "${BREEZE_TEST_FLAGS[@]}" --package-path "$BREEZE_ROOT/desktop" --cache-path "$BREEZE_ROOT/desktop/.build/spm-cache" --disable-sandbox --disable-xctest "$@"
"$BREEZE_ROOT/.venv/bin/python" -m unittest discover -s "$BREEZE_ROOT/scripts" -p 'test_*.py' -v
