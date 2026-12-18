# swarm-speech-server

An authenticated, OpenAI-compatible speech-to-text endpoint — `POST /v1/audio/transcriptions`
and `GET /v1/models` — served on a **CPU** by faster-whisper, from weights pinned file by file
by sha256 and named inside the deployment's own published evidence.

One chart, one shape: one pod, one model, a public hostname and a key on every route. There is
no GPU anywhere in the render, and that is the point of the chart existing beside
`swarm-model-server` rather than inside it.

```bash
helm template ss charts/swarm-speech-server \
  --values charts/tests/cases/speech-whisper-turbo.yaml
charts/tests/speech_server.py          # the five properties a golden cannot state
charts/tests/smoke/speech-server.sh    # kind cluster, real weights, real transcription
```

## Why this is not `swarm-model-server` with a flag

`swarm-model-server` is `runtimeClassName: nvidia` with `nvidia.com/gpu: 1`, and its container
runs `vllm serve`. Neither can be configured away:

- **vLLM's Whisper path is CUDA-only.** There is no CPU build of it that serves
  `/v1/audio/transcriptions`, so no value of `gpu.enabled` turns that chart into this one — the
  chart refuses to render with the GPU off for exactly that reason, and says so.
- **The engine is a different program.** The CPU engine is CTranslate2 through faster-whisper,
  wrapped by [speaches](https://github.com/speaches-ai/speaches) for the OpenAI shape. Its
  configuration is environment variables, its model discovery is a Hugging Face cache scan, and
  its readiness story is the opposite of vLLM's (see below). A `swarm-model-server` that
  carried both would be two charts sharing a name.

What *is* shared is copied deliberately: `files/fetch-weights.py` is byte-identical to the
model server's, and `charts/tests/run.sh` fails if the two ever diverge. A chart published to
an append-only repository carries its own bytes; a symlink would make one chart's history a
function of another's.

## What the engine serves, and what this chart publishes

The image is one FastAPI application with far more in it than this listing claims. The Ingress
publishes exactly two paths, and publishes them as `Exact` rather than `Prefix`:

| Published | |
|---|---|
| `POST /v1/audio/transcriptions` | multipart: `file`, `model`, optional `language`, `prompt`, `temperature`, `vad_filter`, `response_format` (`json`, `verbose_json`, `text`, `srt`, `vtt`) |
| `GET /v1/models` | one entry, with `task: automatic-speech-recognition` and the model's 99 languages |

| Not published | Why |
|---|---|
| `POST /v1/audio/translations` | Whisper's translate-to-English task. Out of scope for v1 (SUP-1126), and an unpublished route is one nobody has to support. |
| `/v1/audio/speech`, `/v1/audio/voices` | Text-to-speech (Kokoro, Piper). No voices are on the volume, so it would 404 anyway — but it is excluded by the Ingress rather than by an accident of the weights manifest. |
| `/v1/realtime`, `/v1/chat/completions`, `/v1/vad` | The WebSocket realtime API, its static console, and a chat proxy pointed at `localhost:11434`. |
| `POST /v1/models/{id}` | Downloads a model from Hugging Face at request time. |
| `DELETE /v1/models/{id}` | `shutil.rmtree` over a model's directory. |
| `/health`, `/api/ps` | The engine's own diagnostics, which the readiness script uses from inside the pod. |

Those last two are why the path type matters, and it is the one ingress decision in this chart
with a consequence rather than a preference. `Prefix` on `/v1/models` also routes
`/v1/models/{id}`, where the engine serves all three methods. In *this* deployment both writes
are already refused — `HF_HUB_OFFLINE=1` makes the download fail and the read-only mounts make
the delete fail, both verified answering 500 — but a published route whose only defence is a
mount flag is a route that should not be published. Under `Exact` the ingress answers 404 before
the engine is reached, and `charts/tests/smoke/speech-server.sh` asserts that for `GET`, `POST`
and `DELETE` alike, together with `/v1/models` itself still answering 200.

**Authentication is not the reason for that narrowness.** Unlike vLLM — which guards `/v1` and
leaves `/metrics`, `/docs` and `/health` open — this engine applies its API-key dependency to
the *whole* application as soon as `API_KEY` is set. Every route above, published or not,
answers `403` without a usable key. The narrowness is about scope: a published route is a
promise.

### The status code is 403, not 401

A request with no `Authorization` header is refused by `fastapi.security.HTTPBearer`, which
answers `403 {"detail":"Not authenticated"}`; a request with the wrong key is refused by the
engine's own comparison, which answers `403 {"detail":"Forbidden"}`. Both are the engine's own
statuses and this chart puts nothing in front of it that could rewrite one into a `401`. If a
`401` is ever required, it is a proxy in the pod — not a value — and it would be a second
container in the evidence snapshot.

## Ready means serving

This is the trap the chart is built around. `GET /health` answers `200` from the moment uvicorn
binds the port — seconds — while the model is loaded **lazily**, on the first request that names
it. A pod marked ready on `/health` publishes an endpoint whose first real caller waits out a
1.51 GiB model load, and whose first caller gets a `404` instead if the weights volume is wrong.

So the probes are an exec script, `files/engine-health.py`, which is rendered into the same
ConfigMap as the weights manifest and is therefore part of what the cloud signs:

| Probe | What it does |
|---|---|
| `startupProbe` | `POST /api/ps/<model>` to load the model (201, or 409 if already loaded), confirms it is resident, then puts **one real transcription** through `/v1/audio/transcriptions` — one second of a sine generated in the script, with `vad_filter=false` so the decoder actually runs. |
| `readinessProbe` | `GET /api/ps` names the model. Cheap, because the startup probe already proved the expensive part. |
| `livenessProbe` | the same question, with a wider timeout. |

Two consequences worth knowing:

- **`WHISPER__TTL` is `-1`.** The engine's default is to unload a model after 300 idle seconds,
  which would make the readiness probe correctly report a healthy endpoint as not serving.
- **An `httpGet` probe is not an option at all**, independently of the laziness: with a key set,
  `/health` is authenticated, so an HTTP probe would need the key in the pod spec in clear —
  and a pod spec is rendered into the manifests and published in the evidence snapshot
  (marketplace trap 4). The script reads it from the environment, where the Secret put it.

## How the model gets its name

`GET /v1/models` has to say `whisper-large-v3-turbo`, because that is the string a client sends
and the Confidential Router registers. Getting there is the one genuinely surprising part of
this chart, and it is the reason the weights volume is mounted **twice**.

The engine answers "which models do I serve" by scanning a Hugging Face hub cache and reading
each repository's model card, so a served model's id *is* its directory name there. The fetcher
therefore writes the verified weights to:

```
<persistentVolume>/hub/models--whisper-large-v3-turbo/snapshots/<revision>/
```

which is what makes `/v1/models` say `whisper-large-v3-turbo` rather than
`deepdml/faster-whisper-large-v3-turbo-ct2`.

But faster-whisper resolves the id it is handed in a fixed order — a **directory** of that name
first, then one of its own size aliases (`large-v3-turbo`, `turbo`, …), then a hub repository —
and a hub repository id with no `/` in it is refused outright with *"Invalid model size
'whisper-large-v3-turbo'"*. A one-word id therefore cannot be loaded through the hub path at
all. So the same snapshot directory is mounted a second time, read-only, at
`<engine.workingDir>/whisper-large-v3-turbo`, where the first branch wins: the weights are
loaded from the volume this chart verified and no hub resolution happens.

Both mounts are the same PersistentVolumeClaim and both are read-only. Nothing is copied, and
`charts/tests/speech_server.py` asserts that the fetcher's `WEIGHTS_DIR`, the engine's
`HF_HUB_CACHE`, the second mount's `subPath` and the model id all agree — a disagreement
between any two of them is a pod that starts, passes its probes and serves nothing.

### `README.md` is in the weights manifest, on purpose

The model card is what the engine reads `library_name: ctranslate2` and the
`automatic-speech-recognition` task out of. Without it the pod starts, `/v1/models` answers
`[]` and every transcription is a 404 — so the card is a file this deployment cannot start
without, and therefore a file whose bytes belong in the evidence beside the weights. The chart
refuses a manifest that does not name it, and `scripts/model-weights-manifest.py --format
ctranslate2` keeps it.

## Sizing, measured

All figures below were taken in a single-node kind cluster on an 8-vCPU Intel Xeon Platinum
8370C, with the container limited to `cpu: "4"` / `memory: 6Gi`, one request at a time, against
two clips: 11.0 s and 110.0 s of the same speech. The host is shared, so the seconds move by up
to about 25% between runs — the ordering is the finding, not the absolute numbers. **QA measures
the real figure on the router cloud's own worker nodes in SUP-1129.**

| `computeType` | `cpuThreads` | `batched` | 11.0 s clip | 110.0 s clip | real-time factor | cgroup `memory.peak` |
|---|---|---|---|---|---|---|
| `int8` | 4 | off (default) | 10.5–11.0 s | 32–41 s | **0.29–0.37** | 1.75 GiB |
| `int8` | 2 | off | 21.6 s | 57–67 s | 0.52–0.61 | 1.82 GiB |
| `float32` | 4 | off | 16.6–17.2 s | 52–55 s | 0.48–0.50 | 4.00 GiB |
| `int8` | 4 | on | 11.0 s | 28–30 s | 0.25–0.28 | 2.92 GiB |

Reading it:

- **A real-time factor of ~0.33 means one pod keeps up with about three simultaneous speakers**
  — or transcribes an hour of recorded audio in about twenty minutes. Size for throughput from
  the 110 s column, not the 11 s one.
- **Short clips are dominated by fixed cost.** Eleven seconds of audio takes ten seconds, which
  is a real-time factor of ~0.95 and looks alarming next to 0.33. Most of it is audio decoding,
  voice-activity filtering and one 30-second Whisper window regardless of how little speech is
  in it.
- **`float32` costs about 50% more time and 2.3x the memory** for an accuracy difference this
  checkpoint was not trained to need. It is offered so a tenant can measure it on their own
  audio rather than take the claim; 6Gi is sized to hold it.
- **More threads than CPUs is slower, not faster.** The chart refuses `cpuThreads` above the
  container's whole-core CPU limit; measured outside the cluster at 8 threads on 8 CPUs, the
  110 s clip took 47–50 s against 41–44 s at 4 on 4.
- **`batched` is off by default and that is measured, not cautious.** It is ~20% faster on the
  110 s clip and ~30% *slower* on the 11 s one, because `BatchedInferencePipeline`'s own setup
  costs more than it saves on a short request — and short utterances are what a chat client
  sends. A deployment that transcribes recordings should turn it on.
- **Startup.** First start: 1.51 GiB fetched and hashed, then loaded, then one probe
  transcription — about 100 s end to end on a fast link. Restart with a populated volume: about
  36 s, because the fetcher re-reads its `.weights-ready` stamp instead of downloading.

## Values

| | |
|---|---|
| `model.id` | The name on `/v1/models`, and two directory names. No `/`. |
| `model.weights` | `repo`, `revision` (a 40-character commit sha), `totalBytes`, `files[]` with `path`/`size`/`sha256`. Build it with `scripts/model-weights-manifest.py --format ctranslate2 <repo>`. |
| `model.computeType` | `int8` (default), `int8_float32`, `int16`, `float32`. The float16 family is refused rather than accepted: CTranslate2 silently falls back to float32 on a device that cannot run it. |
| `model.cpuThreads` | At least 1, at most the container's whole-core CPU limit. |
| `model.batched` | See the table above. There is deliberately no `vadFilter` beside it: voice-activity filtering is on and the engine keeps its default in a pydantic *private* attribute, which is not a settings field and is not read from the environment — a chart value for it would render, validate and do nothing. A client overrides it per request with `vad_filter=false`, which does work. |
| `apiKey` / `existingSecret` | Required, with or without an Ingress. A namespace is not a trust boundary once a second workload is in it. |
| `hostname`, `ingress.*` | Required together. `ingress.paths` must stay under `/v1/`. |
| `persistence.size` | Left empty, sized from the manifest: the weights plus a tenth, rounded up to whole GiB. |
| `resources` | One map for requests and limits, because a cluster space sets `maxLimitRequestRatio: 1`. |
| `probes.*` | Budgets in seconds, turned into `failureThreshold`s. |

Full comments, including every measurement behind a default, are in `values.yaml`;
`values.schema.json` checks shapes and types before a template runs, and
`swarm-speech-server.validate` in `templates/_helpers.tpl` refuses everything that needs a
sentence rather than a type.

## Evidence

The ConfigMap the cloud digests and signs carries three documents: the weights manifest, the
fetcher that enforces it, and the health script that decides the pod is ready. A verifier
reading the published evidence can therefore see which bytes were admitted, the rule that
admitted them, and the test the deployment had to pass before it answered anything.

The hostname is the only field that differs between two deployments of one version, and the
Ingress annotates it as excluded — declared again in the listing's own `evidence.exclude`,
because the listing page shows only what the definition declares.
