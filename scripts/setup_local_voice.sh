#!/usr/bin/env bash
set -euo pipefail

APP_SUPPORT_DIR="$HOME/Library/Application Support/MyTranslation"
VENV_DIR="$APP_SUPPORT_DIR/mlx-venv"
mkdir -p "$APP_SUPPORT_DIR"

UV_BIN="${UV_BIN:-/opt/homebrew/bin/uv}"
if [[ ! -x "$UV_BIN" ]]; then
    UV_BIN="$(command -v uv || true)"
fi
if [[ -z "$UV_BIN" || ! -x "$UV_BIN" ]]; then
    echo "Error: no se encontró 'uv'. Instálalo con: brew install uv" >&2
    exit 1
fi

echo "==> [1/3] Creando entorno Python 3.12 aislado en $VENV_DIR..."
"$UV_BIN" venv --python 3.12 --allow-existing "$VENV_DIR"

echo "==> [2/3] Instalando mlx-audio, FastAPI y dependencias de audio en Apple Silicon..."
"$UV_BIN" pip install --python "$VENV_DIR/bin/python" --upgrade \
    piper-tts==1.9.2 \
    mlx-audio \
    fastapi \
    uvicorn \
    soundfile \
    numpy

mkdir -p "$APP_SUPPORT_DIR/Voices"
(
    cd "$APP_SUPPORT_DIR/Voices"
    for voice in en_US-lessac-low es_ES-davefx-medium; do
        if [[ ! -s "$voice.onnx" || ! -s "$voice.onnx.json" ]]; then
            "$VENV_DIR/bin/python" -m piper_tts.download_voices "$voice"
        fi
    done
)

echo "==> [3/3] Verificando importación de mlx_audio..."
"$VENV_DIR/bin/python" -c "import mlx_audio, fastapi, uvicorn; print('ENTORNO_LOCAL_OK')"
