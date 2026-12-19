#!/bin/bash
# Build machine only. A fresh destination prevents mixing versions or personal files.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:?Specify an empty destination}"
mkdir "$out"
out="$(cd "$out" && pwd)"
pkg="${BLACKHOLE_PKG:-$HOME/Library/Caches/Homebrew/Cask/blackhole-2ch--0.7.1.pkg}"
test "$(shasum -a 256 "$pkg" | cut -d' ' -f1)" = 57b540f27a3e29c37e310e01bee0fdfab76733087e47f997ef9dccf851400dcf
pkgutil --check-signature "$pkg" | grep 'Existential Audio Inc. (Q5C99V536K)'
cp -L "$pkg" "$out/BlackHole2ch.pkg"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
uv python install 3.12.15 --no-bin --install-dir "$work/runtime"
mv "$work/runtime/cpython-3.12.15-macos-aarch64-none" "$out/python"
py="$out/python/bin/python3.12"
uv pip install --python "$py" --target "$work/packages" --link-mode copy --only-binary :all: -r scripts/requirements-macos-arm64.txt
rm -rf "$work/packages/bin"
ditto "$work/packages" "$out/python/lib/python3.12/site-packages"
find "$out/python" -name __pycache__ -type d -prune -exec rm -rf {} +
"$py" -IB -c 'import mlx_audio, fastapi, uvicorn, piper_tts, imageio_ffmpeg, soundfile, mlx.core'
mkdir "$out/Voices"
for voice in en_US-lessac-low es_ES-davefx-medium; do
    for ext in onnx onnx.json; do
        src="${PIPER_DIR:-$HOME/Library/Application Support/MyTranslation/Voices}/$voice.$ext"
        test -s "$src"
        cp -L "$src" "$out/Voices/"
    done
done
snapshot() {
    local model="models--mlx-community--$1" rev="$2"
    local src="${HF_HUB_CACHE:-$HOME/.cache/huggingface/hub}/$model/snapshots/$rev"
    local dst="$out/hub/$model"
    mkdir -p "$dst/refs" "$dst/snapshots/$rev"
    printf %s "$rev" > "$dst/refs/main"
    shift 2
    for item in "$@"; do
        test -s "$src/$item"
        mkdir -p "$dst/snapshots/$rev/$(dirname "$item")"
        cp -L "$src/$item" "$dst/snapshots/$rev/$item"
    done
}
snapshot parakeet-tdt-0.6b-v3 ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15 config.json model.safetensors tokenizer.model vocab.txt
snapshot Qwen3-TTS-12Hz-0.6B-Base-bf16 1eccf1cb2519b5a4e8a95b5f0544f3303568164f config.json generation_config.json merges.txt model.safetensors model.safetensors.index.json preprocessor_config.json tokenizer_config.json vocab.json speech_tokenizer/{config.json,configuration.json,model.safetensors,preprocessor_config.json}
(cd "$out" && find hub Voices -type f -exec shasum -a 256 {} + > SHA256SUMS)
