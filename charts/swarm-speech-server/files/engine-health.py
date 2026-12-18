#!/usr/bin/env python3
"""Answer "is this endpoint serving?" rather than "is its HTTP server up?".

Two modes, which is the whole point of the file.

    engine-health.py --load      the startup probe: load the model and prove it
                                 transcribes, once, before the pod is ready
    engine-health.py             the readiness and liveness probes: the model is
                                 still resident

Why not an HTTP probe on /health. Two reasons, and either one alone would be
enough.

  1. With an API key set — which this chart requires — the engine guards *every*
     route it serves, `/health` included. An `httpGet` probe would therefore
     need the key in the pod spec, and a pod spec is rendered into the manifests
     and published in the evidence snapshot in clear (marketplace trap 4). Read
     from the environment here, the key stays in the Secret where the platform
     protects it.

  2. `/health` answers 200 from the moment uvicorn binds the port, which is
     seconds, while the model is loaded lazily on the first request that names
     it. A pod marked ready on that signal publishes an endpoint whose first
     real caller waits for a 1.51 GiB model to load — and, if the volume is
     wrong, gets a 404 or a 500 instead. "Ready" has to mean "the next
     transcription will be answered", so the startup probe loads the model
     through `POST /api/ps/<model>` and then puts one real request through
     `POST /v1/audio/transcriptions`.

The audio for that request is generated here rather than shipped: one second of
a quiet sine, written to a WAV in memory, with `vad_filter=false` so that the
decoder actually runs instead of the voice-activity filter discarding the clip
before it. It is a few kilobytes of bytes this file computes, so there is no
sample to keep true and nothing extra in the evidence snapshot.

stdlib only.
"""
import io
import json
import math
import os
import struct
import sys
import urllib.error
import urllib.request
import wave

SAMPLE_RATE = 16000
PROBE_SECONDS = 1.0
PROBE_TONE_HZ = 440.0
PROBE_AMPLITUDE = 0.01  # quiet: this is a decoder exercise, not a hearing test
BOUNDARY = "swarm-speech-server-probe-boundary"


def log(message: str) -> None:
    print(f"[health] {message}", flush=True)


def request(method: str, path: str, *, body: bytes | None = None,
            content_type: str | None = None, timeout: float = 30.0):
    base = os.environ.get("SPEECH_BASE_URL", "http://127.0.0.1:8000").rstrip("/")
    headers = {"User-Agent": "swarm-speech-server-health/1"}
    key = os.environ.get("API_KEY", "")
    if key:
        headers["Authorization"] = f"Bearer {key}"
    if content_type:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(base + path, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as err:
        return err.code, err.read()


def loaded_models() -> list[str]:
    status, payload = request("GET", "/api/ps", timeout=10.0)
    if status != 200:
        raise RuntimeError(f"GET /api/ps answered {status}: {payload[:200]!r}")
    return json.loads(payload).get("models") or []


def probe_wav() -> bytes:
    frames = bytearray()
    for index in range(int(SAMPLE_RATE * PROBE_SECONDS)):
        value = int(PROBE_AMPLITUDE * 32767 * math.sin(2 * math.pi * PROBE_TONE_HZ * index / SAMPLE_RATE))
        frames += struct.pack("<h", value)
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(SAMPLE_RATE)
        out.writeframes(bytes(frames))
    return buffer.getvalue()


def multipart(fields: dict[str, str], filename: str, payload: bytes) -> bytes:
    parts = bytearray()
    for name, value in fields.items():
        parts += f"--{BOUNDARY}\r\n".encode()
        parts += f'Content-Disposition: form-data; name="{name}"\r\n\r\n'.encode()
        parts += f"{value}\r\n".encode()
    parts += f"--{BOUNDARY}\r\n".encode()
    parts += f'Content-Disposition: form-data; name="file"; filename="{filename}"\r\n'.encode()
    parts += b"Content-Type: audio/wav\r\n\r\n"
    parts += payload + b"\r\n"
    parts += f"--{BOUNDARY}--\r\n".encode()
    return bytes(parts)


def load(model: str) -> None:
    """Bring the model into memory, idempotently."""
    status, payload = request("POST", f"/api/ps/{model}", timeout=600.0)
    if status not in (200, 201, 409):
        raise RuntimeError(f"POST /api/ps/{model} answered {status}: {payload[:300]!r}")
    log(f"model loaded ({status})")


def transcribe_once(model: str) -> None:
    """One real request through the endpoint the listing publishes."""
    body = multipart(
        {"model": model, "response_format": "json", "vad_filter": "false", "temperature": "0"},
        "probe.wav",
        probe_wav(),
    )
    status, payload = request(
        "POST", "/v1/audio/transcriptions",
        body=body,
        content_type=f"multipart/form-data; boundary={BOUNDARY}",
        timeout=600.0,
    )
    if status != 200:
        raise RuntimeError(f"POST /v1/audio/transcriptions answered {status}: {payload[:300]!r}")
    # The text itself is not checked. A one-second sine has no words in it, and
    # what this proves is that audio reached the decoder and a response came
    # back — not what Whisper makes of a tone.
    json.loads(payload)
    log("transcription answered")


def main() -> int:
    model = os.environ.get("SPEECH_MODEL_ID", "")
    if not model:
        log("SPEECH_MODEL_ID is not set")
        return 1
    starting = "--load" in sys.argv[1:]
    try:
        if starting:
            load(model)
        resident = loaded_models()
        if model not in resident:
            log(f"{model} is not loaded (resident: {resident or 'none'})")
            return 1
        if starting:
            transcribe_once(model)
    except (urllib.error.URLError, OSError, ValueError, RuntimeError, TimeoutError) as err:
        log(f"not serving: {err}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
