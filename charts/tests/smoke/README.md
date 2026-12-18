# Smoke

Five scripts. Three are per listing — `run.sh` for confidential-router,
`confidential-s3.sh` for confidential-s3, `confidential-rag.sh` for Confidential RAG — and
the first two build the images from a checkout of the application's repository, install the
chart into a throwaway kind cluster with an ingress controller in front of it, and then ask
the deployment for the things it exists to do, through the Ingress objects the chart renders
rather than through a port-forward that would prove the pods work and leave the routing
untried.

The third, `patroni.sh`, is per chart rather than per listing, because what it tests is not
a request path: it is whether `patroni-postgresql` elects a leader, promotes a standby when
the leader's node is taken away, and rebuilds an instance whose volume was wiped. None of
that is visible in a render, and all of it is the reason the chart exists.

It also runs with **pod → kube-apiserver blocked**, which is what a cluster space does to
its tenant pods and what the 0.1.0 chart could not bootstrap behind (SUP-215). Behind that
block the Kubernetes-DCS version sits at 0/3 forever; this run is the evidence that the
etcd version does not.

## swarm-speech-server

```bash
charts/tests/smoke/speech-server.sh
KEEP=1 charts/tests/smoke/speech-server.sh      # leave the cluster up to poke at
```

Per chart, and it needs no card — which is the claim it is there to prove. A throwaway kind
cluster with ingress-nginx in front of it, the chart installed from its own case values, and
then the four things the Whisper listing promises, asked through the Ingress rather than
through a port-forward.

The one worth reading the script for is the first. **"Ready" has to mean "serving"**, and this
engine makes that hard in two independent ways: `GET /health` answers 200 from the moment
uvicorn binds its port, and the model is loaded lazily on the first request that names it. A
pod marked ready on `/health` publishes a hostname whose first real caller waits out a 1.51 GiB
load — or gets a 404 if the volume is wrong. The chart's answer is an exec probe that loads the
model and transcribes once before the pod is ready; the smoke's answer is to count the engine's
own `Model … loaded` log lines before and after the first client request. A timing threshold
would be the obvious test and a bad one: this runs on a shared CPU where a cold transcription
and a warm one are not reliably far apart.

Then: a real transcription of eleven seconds of speech, from weights the init container
hash-checked against the attested manifest, with the expected words in it; the same request
with no key and with a wrong key, both refused with **403** — the engine's own status, asserted
as such, because nothing in front of it could turn either into a 401; `GET /v1/models` naming
`whisper-large-v3-turbo` and nothing else; and four routes the listing does not claim —
text-to-speech, translations, `/health` and `/api/ps` — answering 404 through the Ingress.

First run fetches 1.51 GiB of weights into the cluster's volume. That is the slow part and it
is the point: the fetcher, the manifest and the hub-cache layout the engine discovers the model
from are all exercised by it.

## confidential-rag

```bash
charts/tests/smoke/confidential-rag.sh
KEEP=1 charts/tests/smoke/confidential-rag.sh      # leave it up to poke at
```

Docker rather than kind, and no Ingress, because what this asks is not a routing question:
it is whether the pipeline reports what it is doing. Every expensive defect in that listing's
history was a CPU component failing quietly while the deployment looked healthy — `topK`
above the reranker's batch ceiling, thread pools sized from the host instead of the cgroup,
a probe that killed the embedder mid-index — and each one was found by deploying to the
epic's single H100 and reading a citation. None of them needed the card.

So this raises Milvus, the embedder, the reranker, the extraction service, the pipeline, its
indexer and its console on one Docker network, from **the digests the charts pin** and the
configuration they render — the application code is unpacked out of the rendered `-app`
ConfigMap, not read from `files/`, because the ConfigMap is what a deployment runs and what
the cloud signs. Then it submits a document, asks a question through `/v1/search`, and
reproduces the 0.1.5 reranker defect on purpose by asking for more candidates than
`--max-client-batch-size` allows. The run is green only if the degradation reaches the
answer's citations, `/v1/health` and the console's status panel, with the retriever's own
non-zero scores on the citations it degraded.

**Generation is not covered.** vLLM needs the card and nothing in this half changes it;
`/v1/search` is the endpoint that retrieves, reranks and cites without a model writing prose.

First run fetches about 3.5 GiB of embedding and reranking weights from Hugging Face into a
Docker volume and keeps them for later runs. The extraction image carries its own models and
fetches nothing at all.

## patroni-postgresql

```bash
charts/tests/smoke/patroni.sh
KEEP=1 charts/tests/smoke/patroni.sh
```

Three *schedulable* nodes, because the chart's one-per-node anti-affinity is `required` and
a smaller cluster would leave two instances Pending and prove nothing. Every image is
public, so this pulls rather than builds — onto every node up front, since otherwise
`podManagementPolicy: OrderedReady` turns Spilo into three sequential 600 MB pulls.

How the confinement is simulated: CoreDNS and the local-path provisioner are moved to the
control-plane node, which stays unconfined — in a real cluster space they are on the
platform's side of the boundary for the same reason — and then every worker gets a `DROP`
in its `FORWARD` chain for the API server's address. Pod traffic crosses `FORWARD`;
host-network traffic does not, so the kubelet, kube-proxy, kindnet and `kubectl exec` are
all untouched, and a pod gets the TCP timeout a confined space gives it rather than a
refusal.

- the API server is unreachable from inside a database pod, the DCS on the same namespace's
  network is reachable, and no pod in the deployment has a service account token to make an
  API call with even if it could;
- the DCS's three members come up on three distinct nodes, each having bootstrapped the
  cluster rather than tried to join one;
- three instances become ready on three distinct nodes, which means each cloned itself from
  the leader before reporting in;
- `patronictl list` shows one leader, one synchronous standby and one asynchronous replica —
  the shape `synchronous_node_count: 1` of two standbys is supposed to produce;
- the application role and database the post-init hook created exist, and the application
  connects **through the master Service** and lands on the primary;
- the master Service resolves to the two router instances, which is what makes "connect to
  the database" mean "connect to the leader" now that the leader lock is in etcd;
- a committed row survives the leader's node being cordoned and its pod destroyed: a standby
  is promoted, the master Service follows it, and the row is still there. The cordon is
  load-bearing — see the comment in the script. The run prints how long the name took to
  mean the new primary, which is Patroni's promotion plus the router's health check,
  readiness and endpoints;
- the destroyed instance re-joins and streams again;
- and then the SUP-179 shape itself: an instance whose **volume** is deleted along with its
  pod re-clones from the current leader and comes back with the data. That is the case a
  single-instance database came back from healthy and empty;
- one DCS member is thrown away — the rolling-update and drained-node case — and is
  re-admitted to the cluster it was already a member of with an empty volume;
- and then **every** DCS member at once, which is the cloud-wide reboot: the leader lock,
  the member list and the cluster configuration all go, a fresh cluster forms from the same
  static member list, the PostgreSQL members re-register into it, and the leader is still
  the same leader — because failsafe mode held the lock while the store was gone. A write
  lands afterwards, which is the only way to know that all of it ended somewhere usable.

## confidential-s3

```bash
CONFIDENTIAL_S3=~/src/confidential-s3 charts/tests/smoke/confidential-s3.sh
KEEP=1 CONFIDENTIAL_S3=~/src/confidential-s3 charts/tests/smoke/confidential-s3.sh
```

- every workload becomes ready, and the bootstrap Job completes — a started Garage accepts no
  writes until it has one;
- only the console and the S3 endpoint have a hostname: the control plane has a Service and
  no Ingress, and the engine has neither;
- the console serves `/login` through its own Ingress;
- the first-sign-in token redeems for the administrator the parameters seeded, and a bucket
  and a service account are created the way the console creates them;
- an object is put and read back **byte for byte** through the published S3 endpoint with a
  signed request, and an unsigned one is refused;
- the bootstrap Job completes **a second time** against an engine that is already
  bootstrapped. The platform deletes and re-creates Jobs on every reconfigure, so that is not
  a hypothetical: a Job that failed the second time would take every reconfigure with it.

## confidential-router

`run.sh` installs the three charts into a throwaway kind cluster — with the
`ollama` chart the listing deploys alongside them and the PostgreSQL the API
chart brings — and then asks the deployment for the things it exists to do:

- every workload becomes ready, including the migration init container against a
  PostgreSQL that is not up yet when the pod is first scheduled;
- `/health` reports the database round trip, and is **not** reachable from
  outside the cluster;
- the console serves `/login` through its own Ingress;
- a magic-link sign-in, a manual top-up and an API key, obtained the way the
  console obtains them — there is no path that reaches into the database;
- `GET /v1/models` lists exactly the models the chart's `models` list selected,
  and LiteLLM publishes the same names;
- a generation is answered through LiteLLM and Ollama and is metered;
- a streamed generation arrives as more than one chunk, as `text/event-stream`,
  through the Ingress — which is what the SSE annotations are for.

```bash
CONFIDENTIAL_ROUTER=~/src/confidential-router charts/tests/smoke/run.sh
KEEP=1 CONFIDENTIAL_ROUTER=~/src/confidential-router charts/tests/smoke/run.sh   # leave it up
```

## Why it builds the images

`ghcr.io/super-protocol/confidential-router/{router-api,router-ui}` are private
packages of the org. A cluster that deploys this listing needs a pull secret for
them; this script has none, so it builds both from a checkout and loads them into
the node. `ROUTER_API_IMAGE` / `ROUTER_UI_IMAGE` skip the build if you already
have them.

The console image takes no build arguments: it reads its API origin from the
environment the chart sets, so the same image serves whatever `API_HOST` this run
happens to use.

## Why it is not in CI

It wants a kind cluster, an ingress controller, ~3 GB of model weights and a
build of another repository's images. The golden tests in
[`../run.sh`](../run.sh) are what CI runs; this is what a human runs before
changing something structural, and what produced the two fixes recorded in the
SUP-93 pull request.

## swarm-model-server

Two scripts, and neither builds a cluster: a GPU model server cannot be smoke-tested in `kind`, so
these run against a **deployed endpoint** — on the marketplace stand, or on any host that serves the
chart.

```bash
# the artefact a person actually copies out of the deployment's secrets panel
charts/tests/smoke/model-server.py 'https://m.example.com/v1#key=…&model=…' --tools auto

# or an endpoint reached some other way, e.g. a port-forward during development
charts/tests/smoke/model-server.py --base-url http://127.0.0.1:8000/v1 \
    --key … --model … --tools auto --no-evidence

charts/tests/smoke/model-server.py --self-test        # the link vectors; no endpoint needed
charts/tests/smoke/model-throughput.py --base-url … --key … --model …
```

`--tools` is what the listing's card claims, and the run holds the endpoint to it: `auto` demands a
valid tool call back from `tool_choice: "auto"`, `none` demands that a tools request be *refused*
rather than answered with prose. That is why Gemma 2's "no tool calling" is a test and not a
sentence.

What it checks, in order: `/v1/models` is 401 without a key and 401 with a wrong one; a completion
with a `system` message answers (Gemma 2's own template raises on one, which is why this is a check);
streaming terminates with `[DONE]`; tool choice behaves as the card claims; and
`/.well-known/swarm-evidence` serves a JWS, because a router cannot attest what it cannot fetch.

**A shared card is checked one engine at a time, and only on a card.** A deployment using the
`engines` shape publishes a base URL per model — `https://m.example.com/coder/v1`,
`https://m.example.com/chat/v1` — and each one is a connection link of its own, so run the script
once per model. What nothing short of real hardware can tell you is the part that matters most
there: that both engines loaded inside their budgeted fractions, and that the second one did not
start *after* the first had taken more of the card than it declared. `nvidia-smi` on the host and
both scripts against both links is the check; the render tests cover everything up to the point
where memory is actually claimed.

**The engine version must be re-checked here before any bump.** Several vLLM releases start, pass a
readiness probe, serve at full speed and return fluent nonsense on this hardware — a golden render
cannot see that, and neither can `/health`. `charts/swarm-model-server/values.yaml` has the matrix.

