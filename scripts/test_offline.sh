#!/bin/bash
set -euo pipefail
res="${1:?Pass the path to Contents/Resources}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd "$res/Offline" && pkgutil --check-signature BlackHole2ch.pkg | grep 'Q5C99V536K')
for mode in listen clone; do
env -i MODE="$mode" HOME="$tmp" TMPDIR="$tmp" PATH=/usr/bin:/bin:/usr/sbin:/sbin HF_HOME="$tmp/hf" \
  "$res/Offline/python/bin/python3.12" -IB - "$res/LocalVoiceServer/server.py" <<'PY'
import runpy, sys, pathlib, os, subprocess
s = runpy.run_path(sys.argv[1])
assert os.environ['HF_HUB_OFFLINE'] == '1'
assert pathlib.Path(os.environ['HF_HUB_CACHE']).resolve() == s['_offline'].resolve() / 'hub'
tmp = pathlib.Path.home()
for lang, text in [('es','Hola, esta es una prueba de voz.'), ('en','We need to confirm the meeting tomorrow morning.')]:
    audio = s['trained'](s['SynthesizeRequest'](language=lang,text=text,ref_audio_path='')).body
    assert len(audio)>10000
    (tmp/'voice.wav').write_bytes(audio)
    print('Piper', lang, len(audio), flush=True)
from imageio_ffmpeg import get_ffmpeg_exe
subprocess.run([get_ffmpeg_exe(), '-y','-loglevel','error','-i',str(tmp/'voice.wav'),str(tmp/'voice.mp3')],check=True)
ref = s['_ensure_wav_24k_mono'](str(tmp/'voice.mp3'))
assert pathlib.Path(ref).is_file()
if os.environ['MODE'] == 'listen':
    print(s['stt_warmup'](s['WarmupRequest']()),flush=True)
    sys.exit(0)
result = s['synthesize'](s['SynthesizeRequest'](text='This is a test.', language='en', ref_audio_path=ref))
assert len(result.body)>1000
print('Qwen3-TTS',len(result.body))
PY
done
