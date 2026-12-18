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
parameters at int8 through CTranslate2, four CPUs, 6 GiB of RAM, and roughly half an hour of
work per hour of recorded audio. That is the whole reason it exists — it was commissioned
(SUP-1126) to add speech-to-text to a Confidential Router without taking the card away from the
generation model sharing its cloud.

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

The two engine settings are measured rather than chosen, and that measurement is the one place
on this page where the numbers are **not** from a cloud node: a single-node kind cluster on a
shared 8-vCPU host, container limited to the `cpu: "4"` / `memory: 6Gi` this listing reserves,
against 110 seconds of speech.

| Compute type | Threads | 110 s clip (kind cluster) | Peak memory (kind cluster, cgroup) |
|---|---|---|---|
| `int8` | 4 | 32–41 s | 1.75 GiB |
| `int8` | 2 | 57–67 s | 1.82 GiB |
| `float32` | 4 | 52–55 s | 4.00 GiB |

`int8` is the default because it is the faster of the two by about 1.4x and holds less than half
the memory. `float32` is offered because a tenant should be able to measure the accuracy
difference on their own audio rather than take the claim; `memory` is sized to hold it. Four
threads is the maximum because a pool larger than the container's CPU limit does not transcribe
faster — it context-switches, measured in the same kind cluster at 47–50 s for 8 threads on
8 CPUs against 41–44 s for 4 on 4. The figures for the engine's batching mode, also from that
cluster, are in
[`charts/swarm-speech-server/README.md`](../../charts/swarm-speech-server/README.md).

## How fast it is on a cloud node

Measured end to end by QA on the cloud this listing was commissioned for (SUP-1129), at the
defaults it ships: `int8`, 4 threads, `cpu: "4"` / `memory: 6Gi`. "Engine" is a request straight
at the speech endpoint; through a Confidential Router every one of these samples landed within
about 3 s of the direct call — at most 3.2 s, on the 240 s clip, under 3 % and well inside the
±25 % run-to-run spread — so the gatekeeper and the egress sidecar add nothing measurable.

| Audio | Engine, direct | Real-time factor |
|---|---|---|
| 10 s English | 15.9 s | 1.59 |
| 10 s Russian | 16.3 s | 1.63 |
| 60 s English | 34.9 s | 0.58 |
| 60 s Russian | 37.5 s | 0.62 |
| 240 s English | 119.0 s | 0.50 |
| 300 s English | 172.9 s | 0.58 |
| 300 s Russian | 149.3 s | 0.50 |

**It takes two numbers to describe this, not one.** Every request pays a **fixed cost of roughly
12 seconds** before any audio is decoded — container-side decode, voice-activity filtering and
one 30-second Whisper window are paid whatever the file holds — and then transcribes the audio
at **0.50–0.64 of real time**. A short clip is almost entirely the fixed cost, which is why a
ten-second voice note takes about sixteen seconds and is therefore *slower than real time*. Those
two figures put break-even — where a request takes exactly as long as the audio it transcribes —
at around half a minute of speech; that is arithmetic on them, not a measured row.

**What that means for throughput.** Scaling the rows above, one deployment transcribes an hour of
recorded audio in about **30–35 minutes**, provided it arrives as files a minute or longer. It
does **not** keep up with a stream of short clips, which is exactly what a chat client sends: at
1.6x real time for a ten-second note, one speaker dictating continuously already produces audio
faster than one deployment transcribes it. Size from the long-file figure and expect a
chat-shaped workload to queue.

Concurrency does not rescue that. One transcription at four threads already saturates the
container's whole CPU limit — during a five-minute decode the node holding the pod ran about
**4.3 cores above its idle baseline**, against a 4-CPU limit — so a second simultaneous request
shares those four cores rather than finding idle ones.

**The ceiling on a single request is a deadline, not a file size.** Through a Confidential Router
the router's timeout on the transcription route bites long before the 25 MiB body limit does:
240 seconds of audio went through with 2.8 s to spare, and 300 seconds came back as
`upstream_timeout` — roughly four minutes of audio on this deployment, and less on a busier node,
against the 13 minutes of 16 kHz mono WAV that 25 MiB would allow. The number belongs to the
router rather than to this listing, so read it from the router's documented limit for the
transcription route; SUP-1143 settles what it should be. Called directly, with no router in
front, there is no such deadline — the two 300-second rows above are direct calls.

### Measurement conditions

A 16-core worker node of the `qwen-92c2c889` swarm cloud, 2026-12-18, `int8`, 4 threads, the
container limited to `cpu: "4"` / `memory: 6Gi`, one request at a time, English and Russian
speech. **Figures move by up to about 25% between runs**, so every number above is the middle of
a range rather than a constant. The CPU and memory peaks are node-level deltas, not cgroup peaks:
a published cluster space is frozen — no exec, no port-forward — so per-container counters are
unreadable there, and node RAM moved only about 2 points during the decode. The one
per-container `memory.peak` on this page (1.75 GiB) is from the kind run above; a cloud figure
for it needs a deployment left unpublished.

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
`/v1/audio/transcriptions` before the pod is called ready.

On the cloud node a first start took **about 150 seconds** end to end: 29 s to pull the image,
19 s for the init container to fetch and hash-check the 1.51 GiB of weights, then load and prove.
A second deployment onto the same warm image cache was **ready in 46 seconds**, and neither pod
restarted once. The first client request after Ready returned a transcript with no load pause,
which is the claim this section exists to make. (In the kind cluster the same sequence was about
100 seconds cold and about 36 seconds on a restart with the volume already populated.)

## Sizing

| | |
|---|---|
| Cluster space quota (`resources.min`) | `cpu: 4`, `memory: 6Gi`, `storage: 4Gi` |
| Recommended | `cpu: 8`, `memory: 8Gi` |
| Heaviest pod (`resources.maxPod`) | `cpu: 4`, `memory: 6Gi` — there is one pod, and this is it |

**`min` is what a deployment actually gets.** The marketplace sizes a cluster space from
`resources.min`, so deploying this listing reserved **4 CPU / 6 GiB** on `qwen-92c2c889` — not
the 8 / 8 in the `recommended` row, and no field on the deploy form asks for it. Read
`recommended` as the node headroom the throughput figures above assume rather than as a size
anything here grants: one transcription holds all four of the pod's CPUs, so a node with only
those four has nothing left for anything else while it runs. An operator who wants that headroom
gives the cloud a larger node; the pod asks for the `min` figures either way.

`memory: 6Gi` is a 50% margin over the heavier of the two compute types this listing offers
(float32 peaked at 4.00 GiB in the kind cluster), not over the default. `storage: 4Gi` holds the
1.51 GiB of weights plus the part-file being written, and the volume survives a restart so a
moved pod does not pay the download again.

## Evidence

`evidence.exclude` names the one field that differs between two deployments of this version — the
Ingress hostname — and the chart annotates the same field on the object that holds it.

`expectedDigest` is declared as of **0.1.1**, and was measured rather than derived:

```
4a8fd5985a0272b8451da52b5eb12b965f0d968ef7c9b921eede84b1bee05c16
```

Two deployments of 0.1.0 — which renders exactly what 0.1.1 renders — were created into
`qwen-92c2c889.swarm.superprotocol.dev` under two different hostnames, and the cloud published
that value for both. Their pre-apply render digests matched too — the stronger statement,
because it says the exclusion left nothing to differ rather than that two digests happened to
collide. The same value came back a third way, from the other end of the trust chain: a
transcription through a Confidential Router reported it as `usage.evidence_digest`, equal to what
the operator had pinned and to what the cloud published.

## Registering it with a Confidential Router

The connection link in the deployment's outputs goes straight into the router's **Add external
model** field. The router fetches this deployment's evidence, checks its measurement against its
own trust list, pins the TLS certificate the evidence names, and only then proxies a request — so
what it serves is attested rather than asserted, exactly as for a chat model.

`GET /v1/models` answering `whisper-large-v3-turbo` is what the router's external-endpoint
verification checks, and getting a one-word model id out of a hub-cache-driven engine is the one
genuinely surprising thing in the chart. The story is in
[`charts/swarm-speech-server/README.md`](../../charts/swarm-speech-server/README.md#how-the-model-gets-its-name).
