#!/bin/bash
set -euo pipefail
BREEZE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BREEZE_PACKAGE="$BREEZE_ROOT/desktop"
BREEZE_DESTINATION="$BREEZE_ROOT/dist/Breeze Desktop.app"
mkdir -p "$BREEZE_ROOT/dist"
BREEZE_STAGE="$(mktemp -d "$BREEZE_ROOT/dist/.breeze-build.XXXXXX")"
BREEZE_APP="$BREEZE_STAGE/Breeze Desktop.app"
cleanup() {
    if [[ -d "$BREEZE_STAGE/Previous.app" && ! -e "$BREEZE_DESTINATION" ]]; then
        mv "$BREEZE_STAGE/Previous.app" "$BREEZE_DESTINATION"
    fi
    rm -rf "$BREEZE_STAGE"
}
trap cleanup EXIT
BREEZE_CONFIG="${BREEZE_BUILD_CONFIGURATION:-release}"
export CLANG_MODULE_CACHE_PATH="$BREEZE_PACKAGE/.build/clang-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$BREEZE_PACKAGE/.build/spm-cache"
swift build --package-path "$BREEZE_PACKAGE" --cache-path "$BREEZE_PACKAGE/.build/spm-cache" --disable-sandbox -c "$BREEZE_CONFIG" --product BreezeDesktop
BREEZE_BIN="$(swift build --package-path "$BREEZE_PACKAGE" --cache-path "$BREEZE_PACKAGE/.build/spm-cache" --disable-sandbox -c "$BREEZE_CONFIG" --show-bin-path)"
mkdir -p "$BREEZE_APP/Contents/MacOS" "$BREEZE_APP/Contents/Resources/scripts"
cp "$BREEZE_BIN/BreezeDesktop" "$BREEZE_APP/Contents/MacOS/BreezeDesktop"
cp "$BREEZE_ROOT/scripts/desktop_service.py" "$BREEZE_ROOT/scripts/download_model.py" "$BREEZE_APP/Contents/Resources/scripts/"
/usr/bin/python3 - "$BREEZE_APP/Contents/Info.plist" "$BREEZE_ROOT" <<'PY'
import plistlib
import sys
with open(sys.argv[1], 'wb') as stream:
    plistlib.dump({'CFBundleExecutable': 'BreezeDesktop', 'CFBundleIdentifier': 'local.breeze.desktop',
                  'CFBundleName': 'Breeze Desktop', 'CFBundleDisplayName': 'Breeze Desktop',
                  'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': '1.0.0',
                  'CFBundleVersion': '1', 'LSMinimumSystemVersion': '14.0',
                  'NSHighResolutionCapable': True, 'NSPrincipalClass': 'NSApplication',
                  'BreezeWorkspace': sys.argv[2]}, stream)
PY
chmod +x "$BREEZE_APP/Contents/MacOS/BreezeDesktop"
codesign --force --sign - "$BREEZE_APP"
codesign --verify --strict "$BREEZE_APP"
if [[ -d "$BREEZE_DESTINATION" ]]; then
    mv "$BREEZE_DESTINATION" "$BREEZE_STAGE/Previous.app"
fi
mv "$BREEZE_APP" "$BREEZE_DESTINATION"
printf '已构建：%s\n' "$BREEZE_DESTINATION"
