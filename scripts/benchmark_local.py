"""Offline smoke benchmark: Piper WAV -> 16 kHz mono -> Parakeet."""
import os
import sys
import time
import io
import wave
from pathlib import Path

os.environ["HF_HUB_OFFLINE"] = "1"
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Resources/LocalVoiceServer"))
import server
import numpy as np

for run in range(4):
    for lang, text in (("en", "We need to confirm the meeting tomorrow morning."),
                       ("es", "Necesitamos confirmar la reunión de mañana.")):
        start = time.perf_counter()
        wav = server.trained(server.SynthesizeRequest(text=text, language=lang, ref_audio_path="", model_id="piperONNX")).body
        end = time.perf_counter()
        with wave.open(io.BytesIO(wav)) as reader:
            rate = reader.getframerate()
        samples = server._decode_pcm_float32(wav)
        samples = np.interp(np.arange(0, len(samples), rate / 16000), np.arange(len(samples)), samples).astype(np.float32)
        before = time.perf_counter()
        result = server._transcribe_blocking(samples, server._default_stt_model_id)
        print(f"{run} {lang} audio={len(samples)/16000:.2f}s Piper={(end-start)*1000:.0f}ms Parakeet={(time.perf_counter()-before)*1000:.0f}ms {result}", flush=True)
        if not result.strip():
            raise RuntimeError("Empty transcription")
