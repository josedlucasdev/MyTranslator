#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test "$(uname -m)" = arm64
out="$PWD/build/Offline"
mkdir -p "$out"
export OFFLINE_ASSETS="${OFFLINE_ASSETS:-$out/assets}"
if [[ ! -e "$OFFLINE_ASSETS" ]]; then
    bash scripts/prepare_offline.sh "$OFFLINE_ASSETS"
fi
export BUILD_DIR="$out/Applications"
export SWIFT_SCRATCH_PATH="${SWIFT_SCRATCH_PATH:-$out/swift}"
bash scripts/build_app.sh release
app="$BUILD_DIR/MyTranslation.app"
bash scripts/test_offline.sh "$app/Contents/Resources"
codesign --verify --deep --strict "$app"
ln -sfn /Applications "$BUILD_DIR/Applications"
hdiutil create -ov -volname MyTranslation -srcfolder "$BUILD_DIR" -format UDRO "$out/MyTranslation.dmg"
hdiutil verify "$out/MyTranslation.dmg"
