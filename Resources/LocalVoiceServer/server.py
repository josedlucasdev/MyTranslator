#!/usr/bin/env python3
"""Local Apple Silicon MLX voice cloning sidecar server for MyTranslation."""

import argparse
import base64
import tempfile
from functools import lru_cache
import asyncio
import hashlib
import io
import os
import subprocess
import threading
import time
import wave
from pathlib import Path
from typing import Optional

_offline = Path(__file__).resolve().parent.parent / "Offline"
if _offline.is_dir():
    os.environ.update(HF_HUB_CACHE=str(_offline / "hub"), HF_HUB_OFFLINE="1",
                      HF_HUB_DISABLE_TELEMETRY="1", TRANSFORMERS_OFFLINE="1")

import numpy as np
import uvicorn
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import Response, StreamingResponse
from pydantic import BaseModel

app = FastAPI(title="MyTranslation Local Voice Server")

_model_lock = threading.Lock()
_loaded_model_id: Optional[str] = None
_loaded_model = None
_default_model_id = "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16"

_stt_lock = threading.Lock()
_loaded_stt_model_id: Optional[str] = None
_loaded_stt_model = None
_default_stt_model_id = "mlx-community/parakeet-tdt-0.6b-v3"
_ref_cache_dir = Path(
    os.path.expanduser("~/Library/Application Support/MyTranslation/LocalVoiceRefCache")
)


class SynthesizeRequest(BaseModel):
    text: str
    language: str = "en"
    ref_audio_path: str
    ref_text: Optional[str] = None
    speed: float = 1.0
    model_id: Optional[str] = None


class WarmupRequest(BaseModel):
    model_id: Optional[str] = None


def _map_language(code: str) -> str:
    base = (code or "en").lower().split("-")[0]
    mapping = {
        "en": "English",
        "es": "Spanish",
        "pt": "Portuguese",
        "fr": "French",
        "de": "German",
        "it": "Italian",
        "zh": "Chinese",
        "ja": "Japanese",
        "ko": "Korean",
    }
    return mapping.get(base, "English")


def _get_model(model_id: str):
    global _loaded_model_id, _loaded_model
    if _loaded_model is not None and _loaded_model_id == model_id:
        return _loaded_model
    from mlx_audio.tts.utils import load_model

    model = load_model(model_id)
    _loaded_model = model
    _loaded_model_id = model_id
    return model


def _ensure_wav_24k_mono(ref_path: str) -> str:
    src = Path(ref_path)
    if not src.exists():
        raise FileNotFoundError(f"Archivo de referencia no encontrado: {ref_path}")

    if src.suffix.lower() == ".wav":
        try:
            with wave.open(str(src), "rb") as wf:
                if wf.getnchannels() == 1 and wf.getframerate() == 24000:
                    return str(src)
        except Exception:
            pass

    _ref_cache_dir.mkdir(parents=True, exist_ok=True)
    stat = src.stat()
    key = hashlib.sha256(f"{src}:{stat.st_mtime_ns}:{stat.st_size}".encode()).hexdigest()[:16]
    cached_wav = _ref_cache_dir / f"{key}.wav"
    if cached_wav.exists():
        return str(cached_wav)

    ffmpeg_bin = "/opt/homebrew/bin/ffmpeg"
    if _offline.is_dir():
        from imageio_ffmpeg import get_ffmpeg_exe
        ffmpeg_bin = get_ffmpeg_exe()
    elif not os.path.exists(ffmpeg_bin):
        ffmpeg_bin = "ffmpeg"

    cmd = [
        ffmpeg_bin,
        "-y",
        "-i",
        str(src),
        "-ac",
        "1",
        "-ar",
        "24000",
        "-sample_fmt",
        "s16",
        "-t",
        "20",
        str(cached_wav),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 or not cached_wav.exists():
        if src.suffix.lower() == ".wav":
            return str(src)
        raise RuntimeError(f"ffmpeg falló convirtiendo audio de referencia: {proc.stderr[-300:]}")
    return str(cached_wav)


def _encode_wav_bytes(samples: np.ndarray, sample_rate: int) -> bytes:
    arr = np.asarray(samples, dtype=np.float32).squeeze()
    if arr.ndim > 1:
        arr = arr.mean(axis=-1)
    arr = np.clip(arr, -1.0, 1.0)
    pcm16 = (arr * 32767.0).astype(np.int16)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(int(sample_rate))
        wf.writeframes(pcm16.tobytes())
    return buf.getvalue()


@app.get("/health")
def health():
    return {
        "status": "ok",
        "model": _loaded_model_id or _default_model_id,
        "loaded": _loaded_model is not None,
        "busy": _model_lock.locked(),
        "stt_model": _loaded_stt_model_id or _default_stt_model_id,
        "stt_loaded": _loaded_stt_model is not None,
    }


def _get_stt_model(model_id: str):
    global _loaded_stt_model_id, _loaded_stt_model
    if _loaded_stt_model is not None and _loaded_stt_model_id == model_id:
        return _loaded_stt_model
    from mlx_audio.stt.utils import load_model as load_stt_model

    model = load_stt_model(model_id)
    _loaded_stt_model = model
    _loaded_stt_model_id = model_id
    return model


@app.post("/v1/warmup")
def warmup(req: WarmupRequest):
    model_id = req.model_id or _default_model_id
    if _loaded_model is not None and _loaded_model_id == model_id:
        return {"status": "ready", "model": model_id}
    with _model_lock:
        _get_model(model_id)
    return {"status": "ready", "model": model_id}


@app.post("/v1/stt/warmup")
def stt_warmup(req: WarmupRequest):
    model_id = req.model_id or _default_stt_model_id
    if _loaded_stt_model is not None and _loaded_stt_model_id == model_id:
        return {"status": "ready", "model": model_id}
    # Run the first graph compilation before live audio arrives.
    _transcribe_blocking(np.zeros(6400, dtype=np.float32), model_id)
    return {"status": "ready", "model": model_id}


def _decode_pcm_float32(body: bytes) -> np.ndarray:
    if len(body) >= 44 and body[:4] == b"RIFF":
        with wave.open(io.BytesIO(body), "rb") as wf:
            channels = wf.getnchannels()
            frames = wf.readframes(wf.getnframes())
        arr = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0
        if channels > 1:
            arr = arr.reshape(-1, channels).mean(axis=1)
        return arr
    usable = len(body) - (len(body) % 2)
    if usable <= 0:
        return np.zeros((0,), dtype=np.float32)
    return np.frombuffer(body[:usable], dtype=np.int16).astype(np.float32) / 32768.0


def _transcribe_blocking(samples: np.ndarray, model_id: str) -> str:
    import mlx.core as mx

    with _stt_lock:
        model = _get_stt_model(model_id)
        result = model.generate(mx.array(samples))
        text = getattr(result, "text", None)
        if text is None:
            text = str(result or "")
        return str(text).strip()


@app.post("/v1/stt/transcribe")
async def transcribe_stt(
    request: Request,
    sample_rate: int = 16000,
    model_id: Optional[str] = None,
):
    body = await request.body()
    if not body:
        return {"text": "", "elapsed_ms": 0.0}

    try:
        samples = _decode_pcm_float32(body)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Audio PCM/WAV inválido: {exc}") from exc

    if len(samples) < max(400, int(sample_rate * 0.05)):
        return {"text": "", "elapsed_ms": 0.0}

    resolved_model_id = model_id or _default_stt_model_id
    t0 = time.perf_counter()
    try:
        text = await asyncio.to_thread(_transcribe_blocking, samples, resolved_model_id)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Error transcribiendo con Parakeet MLX: {exc}") from exc

    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    return {
        "text": text,
        "elapsed_ms": round(elapsed_ms, 1),
        "model": resolved_model_id,
    }



_voice_dir = _ref_cache_dir.parent / "Voices"
if os.environ.get("MYTRANSLATION_TEST_CACHE"):
    _ref_cache_dir = Path(os.environ["MYTRANSLATION_TEST_CACHE"])
_piper_lock = threading.Lock()


@lru_cache(maxsize=2)
def _piper_voice(path):
    from piper_tts import PiperVoice
    return PiperVoice.load(str(path))


def _voice_file(name, suffix):
    path = (_voice_dir / name).resolve()
    if path.parent != _voice_dir.resolve() or path.suffix != suffix or not path.is_file():
        raise HTTPException(400, f"Falta un modelo local {suffix} válido")
    return path


@app.post("/v1/trained/synthesize")
def trained(req: SynthesizeRequest):
    from piper_tts import SynthesisConfig
    language = req.language.split("-")[0].lower()
    defaults = {"en": "en_US-lessac-low.onnx", "es": "es_ES-davefx-medium.onnx"}
    convert = req.model_id == "rvcVoiceConversion"
    name = defaults.get(language, "") if convert or not req.ref_audio_path else req.ref_audio_path
    if _offline.is_dir() and name in defaults.values():
        path = _offline / "Voices" / name
    else:
        path = _voice_file(name, ".onnx")
    audio = io.BytesIO()
    with _piper_lock, wave.open(audio, "wb") as wav:
        _piper_voice(path).synthesize_wav(
            req.text, wav, SynthesisConfig(length_scale=1 / max(.75, min(1.4, req.speed))))
    data = audio.getvalue()
    if convert:
        model = _voice_file(req.ref_audio_path, ".pth")
        root = _voice_dir.parent / "Applio"
        python = root / ".venv/bin/python"
        if not python.is_file() or not (root / "core.py").is_file():
            raise HTTPException(503, "Falta Applio con .venv y core.py")
        with tempfile.TemporaryDirectory() as tmp:
            src, dst = Path(tmp) / "base.wav", Path(tmp) / "converted.wav"
            src.write_bytes(data)
            index = model.with_suffix(".index")
            index_path = str(_voice_file(index.name, ".index")) if index.is_file() else ""
            command = [str(python), "core.py", "infer", "--input-path", str(src),
                       "--output-path", str(dst), "--pth-path", str(model),
                       "--index-path", index_path]
            subprocess.run(command, cwd=root, check=True, timeout=30)
            data = dst.read_bytes()
    return Response(data, media_type="audio/wav")


@app.post("/v1/clone/stream")
def stream_clone(req: SynthesizeRequest):
    ref = _ensure_wav_24k_mono(req.ref_audio_path)
    def chunks():
        with _model_lock:
            model = _get_model(req.model_id or _default_model_id)
            options = dict(text=req.text, ref_audio=ref, lang_code=_map_language(req.language),
                           speed=max(.75, min(1.4, req.speed)), stream=True,
                           streaming_interval=.48, max_tokens=min(600, max(120, len(req.text)*5)),
                           repetition_penalty=1.05)
            if req.ref_text:
                options["ref_text"] = req.ref_text
            for result in model.generate(**options):
                samples = np.asarray(result.audio, dtype=np.float32).reshape(-1)
                if samples.size:
                    if result.sample_rate != 24000:
                        raise ValueError("Expected Qwen PCM at 24 kHz")
                    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2")
                    yield base64.b64encode(pcm.tobytes()) + b"\n"
        yield b"END\n"
    return StreamingResponse(chunks(), media_type="application/x-pcm16-lines")


@app.post("/v1/clone/synthesize")
def synthesize(req: SynthesizeRequest):
    text = (req.text or "").strip()
    if not text:
        raise HTTPException(status_code=400, detail="Texto vacío")

    model_id = req.model_id or _default_model_id
    try:
        wav_ref = _ensure_wav_24k_mono(req.ref_audio_path)
    except FileNotFoundError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    lang_name = _map_language(req.language)
    ref_text = (req.ref_text or "").strip()
    speed = max(0.75, min(1.4, float(req.speed or 1.0)))
    max_tokens = min(600, max(120, len(text) * 5))

    with _model_lock:
        try:
            model = _get_model(model_id)
            kwargs = {
                "text": text,
                "ref_audio": wav_ref,
                "lang_code": lang_name,
                "speed": speed,
                "max_tokens": max_tokens,
                "repetition_penalty": 1.05,
            }
            if ref_text:
                kwargs["ref_text"] = ref_text

            try:
                results = list(model.generate(**kwargs))
            except TypeError:
                # Fallback if specific model version uses different optional parameter names
                minimal_kwargs = {
                    "text": text,
                    "ref_audio": wav_ref,
                    "max_tokens": max_tokens,
                    "repetition_penalty": 1.05,
                }
                if ref_text:
                    minimal_kwargs["ref_text"] = ref_text
                try:
                    results = list(model.generate(**minimal_kwargs))
                except TypeError:
                    bare_kwargs = {"text": text, "ref_audio": wav_ref}
                    if ref_text:
                        bare_kwargs["ref_text"] = ref_text
                    results = list(model.generate(**bare_kwargs))

            if not results:
                raise RuntimeError("El modelo MLX no generó audio.")

            chunks = [np.asarray(r.audio, dtype=np.float32).squeeze() for r in results if getattr(r, "audio", None) is not None]
            if not chunks:
                raise RuntimeError("La salida de audio estuvo vacía.")

            merged = np.concatenate(chunks) if len(chunks) > 1 else chunks[0]
            sample_rate = getattr(results[0], "sample_rate", None) or getattr(model, "sample_rate", 24000)
            wav_bytes = _encode_wav_bytes(merged, int(sample_rate))
            return Response(content=wav_bytes, media_type="audio/wav")
        except HTTPException:
            raise
        except Exception as exc:
            raise HTTPException(status_code=500, detail=f"Error generando voz local: {exc}") from exc


def main():
    global _default_model_id
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=18421)
    parser.add_argument("--model", default=_default_model_id)
    args = parser.parse_args()
    _default_model_id = args.model
    uvicorn.run(app, host=args.host, port=args.port, log_level="warning")


if __name__ == "__main__":
    main()
