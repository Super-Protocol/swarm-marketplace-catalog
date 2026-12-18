# Whisper large-v3-turbo (CPU)

An authenticated, OpenAI-compatible speech-to-text endpoint whose deployment publishes signed
evidence naming — by sha256 — the exact weight files it is allowed to serve.

```bash
curl https://<your-hostname>/v1/audio/transcriptions \
  -H "Authorization: Bearer $KEY" \
  -F file=@sample.wav -F model=whisper-large-v3-turbo
# {"text":"And so, my fellow Americans, ask not what your country can do for you, …"}
```

**This listing needs no GPU.** It is the first in the model-serving family that does not: 809 M
parameters at int8 through CTranslate2, four CPUs, 6 GiB of RAM, and about three times faster
than real time. That is the whole reason it exists — it was commissioned (SUP-1126) to add
speech-to-text to a Confidential Router without taking the card away from the generation model
sharing its cloud.

## What this model is

OpenAI's `whisper-large-v3-turbo`: the large-v3 encoder with the decoder cut from 32 layers to
4 and re-distilled. About six times faster than large-v3 at near-identical word error rate on
the languages it was distilled for, and the only large Whisper variant that is realistic on a
CPU at all.

| | |
|---|---|
| Parameters | 809 M (1550 M for large-v3) |
| Languages | 99, detected automatically unless `language` is given |
| Context | 30-second windows, chunked by the engine; no length limit on the request |
| Licence | MIT, for the original checkpoint and for the conversion alike |
| Weights served | 1.51 GiB across 6 files, CTranslate2 format |

### The weights are a conversion, and the listing says whose

vLLM is not a candidate here — its Whisper path is CUDA-only — so the engine is CTranslate2
through faster-whisper, which reads its own checkpoint format rather than safetensors. There is
no official CTranslate2 build of this model. The one this listing pins is
[`deepdml/faster-whisper-large-v3-turbo-ct2`](https://huggingface.co/deepdml/faster-whisper-large-v3-turbo-ct2),
the conversion the faster-whisper ecosystem actually uses (350 k downloads a month), produced
with `ct2-transformers-converter --quantization float16` from OpenAI's checkpoint.

That is a second party between the model's author and the deployment, and the listing's answer
to it is the same as for every other set of weights here: the manifest names the conversion
repository, one commit, and the sha256 of every one of its six files, and the deployment refuses
to start on any mismatch. A reader of this listing can hash the 1.51 GiB themselves and compare.
What the evidence attests is *these bytes*, not *a model by this name*.

One file in that manifest is unusual: `README.md`. The engine discovers which repository on its
volume is a servable speech model by reading `library_name: ctranslate2` out of the model card,
so the card is a file this deployment cannot start without — and therefore one whose bytes
belong in the evidence beside the weights.

## The parameters

| | |
|---|---|
| **API hostname** | Where `/v1` is served. Offered pre-filled, with the DNS written for you. |
| **API key** | Generated. Demanded on every route; shown with the outputs together with a connection link that carries it. |
| **Compute type** | `int8` (default) or `float32`. |
| **CPU threads** | 1–4, default 4. |

Both engine settings are measured rather than chosen. In a cluster, with the container limited
to the `cpu: "4"` / `memory: 6Gi` this listing reserves, against 110 seconds of speech:

| Compute type | Threads | 110 s clip | Real-time factor | Peak memory |
|---|---|---|---|---|
| `int8` | 4 | 32–41 s | **0.29–0.37** | 1.75 GiB |
| `int8` | 2 | 57–67 s | 0.52–0.61 | 1.82 GiB |
| `float32` | 4 | 52–55 s | 0.48–0.50 | 4.00 GiB |

A real-time factor around 0.33 means one deployment keeps up with roughly three simultaneous
speakers, or transcribes an hour of recorded audio in about twenty minutes. Size for throughput
from that column rather than from a short clip: eleven seconds of audio takes about ten, because
audio decoding, voice-activity filtering and one 30-second Whisper window are paid regardless of
how little speech is in the file.

`float32` is offered because a tenant should be able to measure the accuracy difference on their
own audio rather than take the claim; `memory` is sized to hold it. Four threads is the maximum
because a pool larger than the container's CPU limit does not transcribe faster — it
context-switches, measured at 47–50 s for 8 threads on 8 CPUs against 41–44 s for 4 on 4.

Full measurement conditions, and the figures for the engine's batching mode, are in
[`charts/swarm-speech-server/README.md`](../../charts/swarm-speech-server/README.md).
**QA measures the real-time factor on the router cloud's own worker nodes in SUP-1129**; the
numbers here are from a single-node kind cluster on a shared 8-vCPU host and move by up to about
25% between runs.

## What it does, and what it does not

Published, authenticated, and everything a client needs:

- `POST /v1/audio/transcriptions` — multipart `file` and `model`, optionally `language`,
  `prompt`, `temperature`, `vad_filter`, and `response_format` as `json` (the default),
  `verbose_json` (per-segment timestamps and the detected language), `text`, `srt` or `vtt`.
- `GET /v1/models` — one entry, `whisper-large-v3-turbo`, with `task:
  automatic-speech-recognition` and the model's language list.

Deliberately absent:

- **No streaming.** Synchronous transcription only (SUP-1126). The engine's WebSocket realtime
  API is in the image and is not published.
- **No translation.** `/v1/audio/translations` — Whisper's translate-to-English task — is out of
  scope for this version.
- **No text-to-speech.** The image carries Kokoro and Piper; no voices are on the volume and the
  routes are not published.

A request with no key, or the wrong key, is refused with **403** rather than 401. That status is
the engine's own, from `fastapi.security.HTTPBearer` and from its key comparison; this listing
deploys nothing in front of it that could rewrite a status code.

## Ready means serving

The engine loads a model lazily, on the first request that names it, and answers `GET /health`
with 200 from the moment it binds its port. A deployment marked ready on that signal would
publish a hostname whose first real caller waits out a 1.51 GiB model load — or gets a 404, if
the volume is wrong.

So the chart's readiness is an exec script, signed into the deployment's evidence alongside the
weights manifest: the startup probe loads the model and then puts one real transcription through
`/v1/audio/transcriptions` before the pod is called ready. First start is about 100 seconds end
to end on a fast link — fetch, hash, load, prove. A restart with the volume already populated is
about 36 seconds.

## Sizing

| | |
|---|---|
| Cluster space quota (`resources.min`) | `cpu: 4`, `memory: 6Gi`, `storage: 4Gi` |
| Recommended | `cpu: 8`, `memory: 8Gi` |
| Heaviest pod (`resources.maxPod`) | `cpu: 4`, `memory: 6Gi` — there is one pod, and this is it |

`memory: 6Gi` is a 50% margin over the heavier of the two compute types this listing offers
(float32 peaked at 4.00 GiB), not over the default. `storage: 4Gi` holds the 1.51 GiB of weights
plus the part-file being written, and the volume survives a restart so a moved pod does not pay
the download again. The `recommended` row leaves the space room for the node to breathe; the pod
itself asks for the `min` figures either way.

## Registering it with a Confidential Router

The connection link in the deployment's outputs goes straight into the router's **Add external
model** field. The router fetches this deployment's evidence, checks its measurement against its
own trust list, pins the TLS certificate the evidence names, and only then proxies a request — so
what it serves is attested rather than asserted, exactly as for a chat model.

`GET /v1/models` answering `whisper-large-v3-turbo` is what the router's external-endpoint
verification checks, and getting a one-word model id out of a hub-cache-driven engine is the one
genuinely surprising thing in the chart. The story is in
[`charts/swarm-speech-server/README.md`](../../charts/swarm-speech-server/README.md#how-the-model-gets-its-name).
