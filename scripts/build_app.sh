#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIGURATION="${1:-release}"
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build}"
APP_BUNDLE="$BUILD_DIR/MyTranslation.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
LOCAL_SERVER_RES_DIR="$RESOURCES_DIR/LocalVoiceServer"

echo "==> Building MyTranslation ($CONFIGURATION)..."
SWIFT_ARGS=(-c "$CONFIGURATION")
if [[ -n "${SWIFT_SCRATCH_PATH:-}" ]]; then
    SWIFT_ARGS+=(--scratch-path "$SWIFT_SCRATCH_PATH")
fi
swift build "${SWIFT_ARGS[@]}"

BIN_PATH="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)/MyTranslation"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: executable not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling app bundle at $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$LOCAL_SERVER_RES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/MyTranslation"
chmod +x "$MACOS_DIR/MyTranslation"
cp "$ROOT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

if [[ -f "$ROOT_DIR/Resources/LocalVoiceServer/server.py" ]]; then
    cp "$ROOT_DIR/Resources/LocalVoiceServer/server.py" "$LOCAL_SERVER_RES_DIR/server.py"
fi
if [[ -n "${OFFLINE_ASSETS:-}" ]]; then
    test -x "$OFFLINE_ASSETS/python/bin/python3.12"
    test -s "$OFFLINE_ASSETS/BlackHole2ch.pkg"
    (cd "$OFFLINE_ASSETS" && shasum -a 256 -c SHA256SUMS)
    ditto "$OFFLINE_ASSETS" "$RESOURCES_DIR/Offline"
elif [[ -f "$ROOT_DIR/scripts/setup_local_voice.sh" ]]; then
    cp "$ROOT_DIR/scripts/setup_local_voice.sh" "$LOCAL_SERVER_RES_DIR/setup_local_voice.sh"
    chmod +x "$LOCAL_SERVER_RES_DIR/setup_local_voice.sh"
fi

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')"
fi
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="-"
    echo "==> Signing bundle with ad-hoc signature (permisos TCC se reinician al recompilar)..."
else
    echo "==> Signing bundle with persistent identity: $SIGN_IDENTITY"
fi

if [[ -n "${OFFLINE_ASSETS:-}" ]]; then
    echo "==> Signing embedded runtime..."
    while IFS= read -r -d '' binary; do
        if file -b "$binary" | grep -q 'Mach-O'; then
            codesign --force --sign "$SIGN_IDENTITY" --options runtime "$binary"
        fi
    done < <(find "$RESOURCES_DIR/Offline/python" -type f \( -name '*.dylib' -o -name '*.so' -o -perm -111 \) -print0)
fi

codesign --force --sign "$SIGN_IDENTITY" \
    --options runtime \
    --entitlements "$ROOT_DIR/MyTranslation.entitlements" \
    "$APP_BUNDLE"

echo "==> Verifying signature..."
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Done: $APP_BUNDLE"
