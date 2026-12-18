# Chart tests

`helm lint` over the charts this repository publishes, and a rendered-output golden for
each case in [`cases.tsv`](./cases.tsv). Run them from the repository root:

```bash
charts/tests/run.sh            # lint + render + diff
UPDATE=1 charts/tests/run.sh   # rewrite the goldens after an intended change
```

A golden holds only the documents the case's own chart produced —
`# Source: <chart>/templates/…`. Subchart output is dropped: a vendored
PostgreSQL bump would otherwise rewrite every golden that installs one, and
those hundreds of lines are the vendor's contract, not this repository's.

The release name and namespace are fixed per listing (`cr` / `confidential-router`,
`cs3` / `confidential-s3`) so the output does not move with whoever ran it.

## The cases

| Case | Axis it pins |
| --- | --- |
| `api-one-model` / `api-three-models` | the `models` list: `models[]` and `endpoints[]` in the rendered `router.yaml` are built from it |
| `api-billing-disabled` / `api-billing-stripe` | the billing mode: no purchases at all, versus real card payments. The third provider, `manual`, mints credit from a signed link and the chart refuses it (SUP-167) |
| `api-no-models` | an empty selection: an empty catalogue renders, rather than a chart that cannot be installed — and the deployment's own endpoint still does, because the chat verifies this router's channel and locks without it (SUP-255) |
| `api-external-postgres` | `postgresql.enabled: false` with a DSN of the deployment's own |
| `litellm-one-model` / `litellm-three-models` | the same list on the other side, so the two charts' model names can be diffed against each other |
| `litellm-no-models` | an empty selection: no proxy at all — one inert ConfigMap, because a marketplace component has to render something for the cloud to accept it (SUP-245) |
| `api-bootstrap-token` | the SUP-95 auth seam: the one `CR_API_*` env var, rendered only when a token is set |
| `api-mail-smtp` | SMTP mail configured (SUP-269), with `magicLink.enabled: false` as the listing sets it — the emailed code is the only mail sign-in: every mail value — provider, sender, reply-to, host, port, security, user, password — in the Secret, and the attested env list the same `optional` references every other case renders |
| `api-invite-only` | the SUP-173 auth seam: `requireInviteForSignUp` rendered only while it is on, so the chart stays bootable on an image that predates the key |
| `api-signup-grant` | the SUP-249 billing seam: `signupGrantMicros` rendered from whole USD only while it is above zero, so the chart stays bootable on an image that predates the key |
| `api-endpoint-hostname` | an endpoint that names a hostname of its own: a parameter, so it is rendered as a literal rather than as `${ROUTER_PUBLIC_HOSTNAME}`, and the public ConfigMap does not carry that key at all (SUP-211) |
| `api-external-only` | what the listing renders by default from 0.13.0 (SUP-245): no built-in model and the egress on — a router that serves only the external endpoints an administrator registers, and still publishes its own endpoint under `${ROUTER_PUBLIC_HOSTNAME}` (SUP-255). With the listing's auth block, so `local_stack.py` also pins the API Ingress and the first-sign-in token on this shape (SUP-248, SUP-269) |
| `api-external-endpoints` | the attested egress on (ADR-008): the gatekeeper as a second container, the shared `emptyDir` they talk through, and `CR_API_SECRETS_KEY` in the Secret rather than in the attested `router.yaml`. Every other `api-*` case has it off, which is the other half — a chart that still boots an image predating the key |
| `ui-default` | the console's env and ingress; run.sh renders it against a second hostname as well, because one pinned image has to serve any API origin |
| `ollama-one-model` / `ollama-gpu` | the model server and its GPU switch: an explicit zero device request without one; the device count, the `nvidia` runtime class and the GPU toleration together with one |
| `ollama-no-models` | an empty selection: no Deployment, no Service, no volume — one inert ConfigMap — with the GPU switch on, which therefore reaches nothing (SUP-245) |
| `s3-default` | what the confidential-s3 listing deploys: two hostnames, credentials derived from seeds, the bundled engine and the bundled PostgreSQL |
| `s3-virtual-host` | `server.s3_domains` in the gateway's config — the one line between an SDK that works out of the box and one that has to be told to use path style |
| `s3-external-postgres` | `postgresql.enabled: false` with a DSN of the deployment's own |
| `s3-explicit-credentials` | a real master key and a real Garage credential instead of seeds; the chart checks both shapes rather than trusting them |
| `s3-large-volumes` | the large end of the form, and the engine's layout capacity, which is derived from the data volume rather than set beside it |
| `model-server-two-engines` | two models on one card (SUP-332): the `engines` shape — one container, two command lines in the attested `engines.json`, a weights manifest and a prefix each, and the only case with no listing behind it, because nothing published serves two models yet |
| `speech-whisper-turbo` | the CPU speech server (SUP-1127): Whisper large-v3-turbo through faster-whisper, with no card anywhere in the render — the one listing in the model-serving family that reserves no GPU, and the only chart here whose readiness is an exec script because its engine authenticates `/health` and loads its model lazily |

The model server was otwld's `ollama` chart up to listing 0.12.x. It is
`confidential-router-ollama` from 0.13.0, because a router serving only external
endpoints has to be able to deploy no model server at all, and a component cannot
be skipped by the listing — so the chart decides from the `models` list itself
(SUP-245).

## Beyond lint and goldens

The checks below in `run.sh` are not a golden diff, and each exists because a golden diff
cannot answer the question:

- **Every container is admissible on a cluster space** (`limitrange.py`). A cluster space
  carries a LimitRange the cloud writes itself: a 100m / 128Mi floor, and a request/limit
  ratio of 1. A container under the floor, or one declaring no resources at all and handed a
  2:1 pair by that same LimitRange, is refused at admission — so the pod never exists, and
  nothing an operator looks at says "quota". It reads as "the app is broken". Four sub-floor
  containers shipped that way before this check existed (SUP-238), and a golden diff held
  every one of their numbers without a word.

- **No rendered pod spec defines the same key twice** (`duplicate_keys.py`). Several lists in a
  pod spec are maps to the API server — `env` by name, `volumes` and `containers` by name,
  `volumeMounts` by mount path, `ports` by number and by name — and server-side apply, which is
  how the cloud writes a manifest, refuses a document that carries one key twice. A duplicate
  whose two values agree is invisible to everything else here: it renders, lints, diffs, boots,
  serves and digests to a stable snapshot. What it breaks is the WRITE, so it surfaces as a
  published deployment that cannot be reconfigured, long after the listing shipped —
  `conversational-analyst-agent` 0.5.1 and 0.6.0 set `RAI_PROCESS_ROLE` once in the vendored
  subchart and once in `back.extraEnv`, and the stand's `unpublish -> reconfigure -> publish`
  could not run at all (found on SUP-896, fixed in 0.6.1 on SUP-899). Checked on the render of
  every local case, because the two halves of a duplicate are usually a chart's and a
  subchart's and only the render holds both.

- **The heaviest pod the charts render is within the `maxPod` the listing declares**
  (`max_pod.py`). `resources.maxPod` is what the cloud requires one node to be able to hold, and
  the LimitRange `max` of the space. Declared below the heaviest pod the charts actually render,
  the pod is refused at admission by a LimitRange sized from it, or stays Pending because
  placement chose a cluster for a pod smaller than the real one — the same outage `limitrange.py`
  exists for, arriving from the listing rather than from a chart. The unit is the
  POD, not the container `limitrange.py` weighs: a pod's demand is its containers' limits summed,
  or its heaviest init container, whichever is larger, and four admissible 200m containers are an
  800m pod. A listing that declares no `maxPod` passes — the cloud falls back to
  `resources.min`, which is the behaviour every listing had before the field existed (SUP-824).

- **Every object, parsed as a cluster parses it** (`inventory.py`). A template that loses a
  `---` glues two objects into one document; the golden is regenerated from the same broken
  render so the diff is empty, and `helm lint` reads the merged document as the second object
  and finds nothing wrong. The cluster applies one and silently drops the other. That happened
  here, to the confidential-s3 gateway's Service, and it presented as an S3 endpoint answering
  503 through an Ingress pointing at nothing.

- **Every engine in the pod is published, authenticated and alone on its port**
  (`engine_routing.py`). Three agreements between the Ingress, the Service and the engines' own
  command lines, each of which renders perfectly from one side while serving nothing from the
  other: the published path is the engine's own `--root-path` (publish `/coder/v1` to an engine
  that was not told that prefix and every request is a 404), the Ingress backend is that engine's
  port (crossing two differs by one digit and serves each model under the other's name, with the
  pod Ready), and nothing published escapes `/v1`. It also holds the two things that are true of
  one engine or ten: the key is on no command line — including the ones that moved into a
  ConfigMap — and exactly one container asks for the card while every other one asks for zero in
  writing.

- **A prefixed path is authenticated, not merely routed** (`root_path_guard.py`). The assumption
  the whole shared-card routing rests on, and the only one whose failure is a security hole rather
  than an outage: vLLM compares a request's path against `("/v1", "/v2", "/inference")` to decide
  whether to demand the key, so an engine that routed `/coder/v1/...` without stripping its root
  path first would serve an unauthenticated inference endpoint on a public hostname. It holds
  because the middleware strips `scope["root_path"]` and Starlette strips it again; the check drives
  vLLM's middleware, copied verbatim, over a FastAPI app as an ASGI app. The versions that serve are
  the pinned image's — this is the canary for the semantics moving under a later engine bump.

- **The supervisor does what Kubernetes would have done for a second container**
  (`supervisor_guard.py`). Engines that share a GPU share a container, because a device is
  allocated to a container; so noticing that one died, stopping it on a delete and keeping its logs
  apart are all this repository's job now. Exercised with fake engines — an engine is whatever
  `engines.json` says it is — over every promise `files/run-engines.py` makes, plus the readiness
  probe beside it, which is the only thing that makes "Ready" mean both models.

- **The CPU speech server keeps its guarantees in the render** (`speech_server.py`). Five
  properties a golden diff restates rather than asserts. (1) **No GPU anywhere** — the listing's
  distinguishing claim is Whisper on CPU with the card left to the generation model, and a
  `runtimeClassName`, a GPU resource of any value or a `-cuda` tag renders, lints and goldens
  perfectly. Note that `nvidia.com/gpu: "0"` is a failure *here* while being mandatory in
  `text-embeddings-server`: that chart is a component that can land in a space holding a card,
  where a LimitRange would default a missing request to the reserved count; this one is a listing
  whose space reserves no GPU at all. (2) **The three weight paths agree** — the fetcher's
  `WEIGHTS_DIR`, the engine's `HF_HUB_CACHE` and the `subPath` of the second mount that makes a
  one-word model id resolve to a local directory are written in three places, and a disagreement
  between any two is a pod that starts, passes its probes and serves nothing. (3) **Ready means
  loaded** — no probe is an `httpGet` (with a key set this engine authenticates `/health`, so an
  HTTP probe would need the key in the pod spec in clear) and the startup probe is the one that
  loads, because `/health` answers 200 long before any model is resident. (4) The key is by
  reference only. (5) The two published routes reach the Service that exists.

- **Every image pinned by a real digest** (`digests.py`). The cases set their image digests
  explicitly, so the goldens stay stable across an image bump — and say nothing about what the
  chart itself would pull. A listing overrides the defaults too, which leaves an empty or
  placeholder default invisible until somebody runs `helm install` with no `--set`, or until a
  chart is published to an append-only repository carrying a digest nobody can pull.

  Whether that digest names an image anyone built from a revision we reviewed is a different
  question, and `digests.py` cannot ask it: a well-formed digest of nothing in particular
  passes here. `scripts/verify-pins/` asks it, of every chart and every listing, by verifying
  the attestation over each first-party digest and reading the source commit out of it.
- **No consumer value in an attested manifest** (`consumer_fields.py`). The two-consumer render
  below cannot see this one: it renders the chart with fixed values, while `consumer.*` is
  resolved by the marketplace when it turns a definition into values — so the gap is the seam
  between the listing and the chart. confidential-s3 0.1.0 passed `consumer.user.email` and
  `consumer.organization.name` straight into the control plane's environment; it rendered,
  deployed and worked, and made the evidence digest a property of who deployed it. A real
  deployment is what found it.

  Run against every listing that passes one, and once per set of case values. Both halves of
  that sentence are SUP-241: the check existed and was wired to confidential-s3 alone, while
  `confidential-router` passed the deployer's address into two chart values — one sealed, one a
  literal in two containers' env lists — and a chart renders an env var only on the path that
  uses it, so a single set of values clears the paths it happens to exercise and is silent about
  the rest. A path whose marker reaches nothing is reported rather than passed; lists are walked,
  because an address passed as a one-entry list was invisible to the first version of this.
- **Two consumers, one version.** The confidential-s3 chart is rendered twice, under two
  hostnames in two namespaces, and every field that differs has to be a declared exclusion.
  This is `cli/evidence-preview.js` done on the chart, and it is the only check that catches
  a hostname leaking into a manifest outside an Ingress — which renders perfectly, deploys
  perfectly, and quietly makes every deployment of the version attest a different digest.
  It found one: the console's `S3_PUBLIC_ENDPOINT`.
- **The listing declares what the chart annotates.** An exclusion the chart applies and the
  definition does not is a digest shown beside "no exclusions", which answers the only
  question that matters about it wrongly.
- **Two consumers, one version — field by field** (`evidence_drift.py`). The same question as
  the confidential-s3 check above, asked about `confidential-router` and asked of JSON Pointers
  rather than of diff lines. The line-based version passes as long as no unexpected *string*
  appears, which cannot see a field that differs by being absent on one side, cannot tell an
  excluded field from one that merely contains an excluded hostname, and cannot tell that an
  exclusion pointer has gone stale. All three matter here: the router's hostname-derived values
  live in ConfigMaps whose whole `/data` is excluded, and one of those keys is rendered only for
  a campaign (SUP-211). It also checks that each pointer resolves to a real field, and that the
  chart's annotations and the listing's `evidence.exclude` agree in **both** directions — an
  exclusion the listing does not declare is a digest shown beside an incomplete answer, and one
  the listing declares and the chart no longer applies is a disclosure of something that is not
  happening. The second direction is invisible to the drift comparison: if the field stopped
  being rendered, nothing differs and nothing fails, while the listing goes on advertising that
  it was left out.

  What varies between the two shapes is the caller's to choose, and "two consumers" means
  everything a consumer brings rather than the hostname they typed: the router is also rendered
  with two different deployer addresses, which is the difference that no listing may ever declare
  because declaring it admits one deployer. Secret values are not compared — the platform's
  canonical rules drop `/data`, `/stringData` and `/immutable` from every Secret — which is both
  what makes a Secret the right carrier for such a value and what makes the comparison possible
  to ask about one at all.
- **Every route the router API serves is published or kept inside, on purpose**
  (`api_routes.py`). A controller answers in-process whatever its prefix is; on a deployment it
  answers only if `ingress.paths` routes that prefix, and the Ingress renders exactly what it is
  given. The data export/import and the invitation codes CSV shipped under `/admin`, which was
  not on the list, and were a 404 from nginx on every deployment (SUP-275). The check holds a
  list of every route the pinned API mounts, each marked published or internal, against the
  rendered Ingress. The router's source is not here, so when bumping the API image run it with
  `ROUTER_SRC=<checkout>`: a controller route the list does not name fails.
- **The route scan reads every decorator shape, or says which it cannot**
  (`route_decorators.py`). That scan reads controllers as text, so its one unacceptable failure is
  the silent one: a decorator it could not read used to contribute no route, and a route it does
  not see reads as every route named. `@Post([CONSOLE_EVENTS_PATH, LEGACY_CONSOLE_EVENTS_PATH])`
  was that miss — the console ingest moved to `/v1/console-events` in SUP-463 and nothing said so
  (SUP-482). It now reads an empty argument, an inline path, an array of them and a module-level
  `const NAME = 'path'`, and reports any other shape with its file and line. The `*.controller.ts`
  name is checked the same way rather than trusted — it is this repository's expectation and not
  Nest's requirement, so a controller under another name would otherwise be a route nobody reads,
  which is SUP-275 one filename away. Each shape is exercised here against fixture controllers,
  and each case asserts either the routes declared or a failure naming where — never nothing.
- **Mail configuration moves nothing attested** (`mail_invariance.py`). The router case is
  rendered with no mail, with SMTP under two different hosts, senders and credentials, and with
  Resend, and every attested field has to be identical across all four — not merely excluded:
  an exclusion is still something a pinned digest has to be told about, and no part of a mail
  setup has a reason to reach an attested object. The SMTP password and the Resend key have to
  be in the Secret and in no other rendered object (SUP-269).
- **Every placeholder has something that fills it** (`config_placeholders.py`). `router.yaml` is
  attested, so neither a secret nor a hostname is written into it — both are `${VAR}` the router's
  config loader substitutes from the environment. A placeholder with no value does not degrade:
  the loader throws before the first listener, so the deployment is a crash loop and no render
  error and no golden diff would have mentioned it. Checked in both directions, because a variable
  nothing refers to is dead configuration and, in the public ConfigMap's case, a field excluded
  from the snapshot for no reason.
- **The listing declares every image its charts render** (`declared_images.py`). A component's
  `images:` block is an allow-list and the render path is fail-closed on it, so an image the
  listing does not declare refuses the whole deployment — and a digest bumped in one file and not
  the other makes the listing advertise a pin the cluster never pulls. `helm template` reads
  neither the listing nor the digest it declares, so no golden diff can see either. A second
  container added to a chart is exactly the shape of change that walks into it.

- **The two containers of the egress agree about the two things between them.** The sidecar
  watches a file router-api renders and answers on a loopback port router-api polls, and nothing
  in a cluster checks that the two were told the same path, the same mount, the same port or a
  group that can actually open a 0640 file. Each disagreement is an egress that serves nothing
  with both containers Ready.

- **Misconfigurations are refused at render time.** Each one is a mistake that would deploy
  cleanly and then not work: an unpinned image, an Ingress with no class, a Garage key in a
  shape Garage refuses, a master key that is not 32 bytes, an AES key that is not 32 bytes.

- **The egress sidecar the listing declares boots on an empty endpoint list**
  (`sidecar_boot.sh`, its own CI job because it needs docker). Every fresh deployment's
  sidecar first reads `endpoints: []`, and an endpoint can only be registered through the
  API in the same pod. Listing 0.13.0 declared a build that exited 4 on that document, so
  the pod never became Ready and the API hostname answered 503 on every path — the admin
  page included (SUP-248). A digest is a property of the binary behind it; nothing
  rendered could see it.

## Smoke

`smoke/` installs a listing into a throwaway kind cluster and drives it through the Ingress
objects the charts render. Not in CI — it wants a cluster, an ingress controller and a build
of another repository's images — but it is what proves a chart deploys rather than renders:

```bash
CONFIDENTIAL_ROUTER=~/src/confidential-router charts/tests/smoke/run.sh
CONFIDENTIAL_S3=~/src/confidential-s3      charts/tests/smoke/confidential-s3.sh
```
