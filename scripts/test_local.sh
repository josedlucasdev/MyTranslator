#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export HF_HUB_OFFLINE=1
export MYTRANSLATION_TEST_CACHE="$(mktemp -d)"
python="$HOME/Library/Application Support/MyTranslation/mlx-venv/bin/python"
server=Resources/LocalVoiceServer/server.py
if [[ -n "${TEST_APP:-}" ]]; then
    python="$TEST_APP/Contents/Resources/Offline/python/bin/python3.12"
    server="$TEST_APP/Contents/Resources/LocalVoiceServer/server.py"
fi
export LOCAL_TEST_PORT="$("$python" -IB -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
if [[ -n "${TEST_APP:-}" ]]; then
    HOME="$MYTRANSLATION_TEST_CACHE" HF_HOME="$MYTRANSLATION_TEST_CACHE/hf" PATH=/usr/bin:/bin:/usr/sbin:/sbin "$python" -IB "$server" --port "$LOCAL_TEST_PORT" &
else
    "$python" -B "$server" --port "$LOCAL_TEST_PORT" &
fi
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; rm -rf "$MYTRANSLATION_TEST_CACHE"' EXIT
curl -fsS --retry 20 --retry-connrefused --retry-delay 1 "http://127.0.0.1:$LOCAL_TEST_PORT/health" >/dev/null
swift test "$@"
