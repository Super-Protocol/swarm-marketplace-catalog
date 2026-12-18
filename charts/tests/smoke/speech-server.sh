#!/usr/bin/env bash
#
# Installs swarm-speech-server into a throwaway kind cluster and asks the
# deployment for the four things the listing promises, through the Ingress the
# chart renders rather than through a port-forward — because what the listing
# publishes, and what it keeps inside the cluster space, is half of the claim.
#
#   charts/tests/smoke/speech-server.sh
#   KEEP=1 charts/tests/smoke/speech-server.sh     # leave the cluster up
#
# Needs: kind, kubectl, helm, docker, curl, python3. No card, by construction.
#
# What it asserts, and why each one is here rather than in a render test:
#
#   1. The pod goes Ready only once the model is loaded. The render shows a
#      startup probe; only a cluster shows that the probe passes and that the
#      first request after Ready is answered rather than waited on. This is the
#      "Ready is not serving" trap, and it is the whole reason the probes in
#      this chart are an exec script instead of `httpGet /health`.
#   2. A real transcription comes back, with the right words in it, from weights
#      the init container fetched and hash-checked against the attested
#      manifest. A chart that renders perfectly and serves a model it could not
#      verify is the failure this whole shape exists to prevent.
#   3. The same request with no key is refused — with 403, which is this
#      engine's own status and is asserted as such. Nothing in front of it
#      rewrites statuses, so a test expecting 401 here would be testing a proxy
#      this listing does not deploy.
#   4. `GET /v1/models` names the model the listing advertises, and a route the
#      listing does not claim — text-to-speech — is not published at all.
#
# The first run downloads 1.51 GiB of weights into the cluster's volume. That is
# the slowest part and it is the point: the fetcher, the manifest and the layout
# the engine discovers the model from are all exercised by it.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
cd "$root"

CLUSTER=${CLUSTER:-swarm-speech-smoke}
NS=${NS:-speech-server}
HOST=${HOST:-speech.swarm-speech-server.test}
KEY=${KEY:-smokekeyAAAAAAAAAAAAAAAAAAAAAAAA}
CASE=${CASE:-charts/tests/cases/speech-whisper-turbo.yaml}
INGRESS_NGINX=${INGRESS_NGINX:-https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.12.1/deploy/static/provider/kind/deploy.yaml}
# 11 seconds of a well-known public speech sample, used by whisper.cpp's own
# tests. Any 16 kHz mono WAV works; `EXPECT` is what the transcript has to
# contain.
SAMPLE_URL=${SAMPLE_URL:-https://raw.githubusercontent.com/ggml-org/whisper.cpp/master/samples/jfk.wav}
SAMPLE=${SAMPLE:-/tmp/swarm-speech-smoke-sample.wav}
EXPECT=${EXPECT:-ask not what your country can do for you}

step() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()   { printf '  ok    %s\n' "$*"; }
die()  { printf '  FAIL  %s\n' "$*" >&2; exit 1; }
call() { curl -s --resolve "$HOST:80:127.0.0.1" "$@"; }

cleanup() {
  local code=$?
  if [ $code -ne 0 ]; then
    printf '\n--- pods ---\n' >&2
    kubectl get pods -n "$NS" -o wide >&2 || true
    kubectl describe pod -n "$NS" -l app.kubernetes.io/name=swarm-speech-server >&2 || true
    kubectl logs -n "$NS" deploy/swarm-speech-server --all-containers --tail=60 >&2 || true
  fi
  if [ -z "${KEEP:-}" ]; then
    kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
  else
    printf '\nCluster %s left up. Delete it with: kind delete cluster --name %s\n' "$CLUSTER" "$CLUSTER"
  fi
}
trap cleanup EXIT

step "sample audio"
[ -f "$SAMPLE" ] || curl -sfL -o "$SAMPLE" "$SAMPLE_URL"
ok "$SAMPLE ($(stat -c%s "$SAMPLE") bytes)"

step "kind cluster"
kind get clusters 2>/dev/null | grep -qx "$CLUSTER" \
  || kind create cluster --name "$CLUSTER" --config "$here/kind.yaml" >/dev/null
kubectl cluster-info --context "kind-$CLUSTER" >/dev/null
ok "$CLUSTER"

step "ingress controller"
kubectl apply -f "$INGRESS_NGINX" >/dev/null
# The controller Pod does not exist the instant `apply` returns, and `kubectl
# wait` on a selector that matches nothing fails immediately rather than waiting
# — so poll until there is a Pod to wait on, then wait on it.
for _ in $(seq 1 60); do
  [ -n "$(kubectl get pod -n ingress-nginx -l app.kubernetes.io/component=controller \
      -o name 2>/dev/null)" ] && break
  sleep 2
done
kubectl wait --namespace ingress-nginx --for=condition=ready pod \
  --selector=app.kubernetes.io/component=controller --timeout=300s >/dev/null
ok "ingress-nginx"

step "install"
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
helm upgrade --install speech charts/swarm-speech-server \
  --namespace "$NS" --values "$CASE" \
  --set hostname="$HOST" --set apiKey="$KEY" \
  --wait --timeout 45m >/dev/null
ok "swarm-speech-server, Ready"

# 1. Ready means serving, asked of the engine's own log rather than of a
#    stopwatch. The model has to have been loaded BEFORE the pod was Ready —
#    `helm --wait` has returned, so the startup probe is the only thing that
#    could have loaded it — and the first client request must not load it again.
#    A timing threshold would be the obvious test and a bad one: this runs on a
#    shared CPU where a cold transcription and a warm one are not reliably far
#    apart.
loads() {
  kubectl logs -n "$NS" deploy/swarm-speech-server -c speaches \
    | grep -c "Model whisper-large-v3-turbo loaded" || true
}
step "ready means the model is loaded"
before=$(loads)
[ "$before" -ge 1 ] || die "the engine logged no model load before the pod was Ready"
started=$(date +%s)
body=$(call -o /tmp/swarm-speech-smoke-first.json -w '%{http_code}' \
  -X POST "http://$HOST/v1/audio/transcriptions" \
  -H "Authorization: Bearer $KEY" -F "file=@$SAMPLE" -F "model=whisper-large-v3-turbo")
elapsed=$(( $(date +%s) - started ))
[ "$body" = "200" ] || die "the first request after Ready answered $body"
after=$(loads)
[ "$after" = "$before" ] || die "the first client request loaded the model ($before -> $after \
loads), so Ready meant 'the HTTP server answers' rather than 'the next request is served'"
ok "loaded $before time(s) before Ready, none since; first request answered 200 in ${elapsed}s"

step "the transcript"
text=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["text"])' /tmp/swarm-speech-smoke-first.json)
printf '        %s\n' "$text"
printf '%s' "$text" | grep -qi "$EXPECT" || die "the transcript does not contain: $EXPECT"
ok "transcribed from weights the init container hash-checked"

step "no key is refused"
code=$(call -o /dev/null -w '%{http_code}' -X POST "http://$HOST/v1/audio/transcriptions" \
  -F "file=@$SAMPLE" -F "model=whisper-large-v3-turbo")
# 403 and not 401: `fastapi.security.HTTPBearer` answers 403 for a missing
# credential and this engine's own key check answers 403 for a wrong one. The
# chart puts nothing in front of it that could turn either into a 401.
[ "$code" = "403" ] || die "an unauthenticated transcription answered $code, expected 403"
ok "403"

step "a wrong key is refused"
code=$(call -o /dev/null -w '%{http_code}' -X POST "http://$HOST/v1/audio/transcriptions" \
  -H "Authorization: Bearer notthekey" -F "file=@$SAMPLE" -F "model=whisper-large-v3-turbo")
[ "$code" = "403" ] || die "a wrong-key transcription answered $code, expected 403"
ok "403"

step "GET /v1/models"
models=$(call "http://$HOST/v1/models" -H "Authorization: Bearer $KEY")
printf '%s' "$models" | python3 -c '
import json, sys
data = json.load(sys.stdin)["data"]
ids = [model["id"] for model in data]
assert ids == ["whisper-large-v3-turbo"], ids
assert data[0]["task"] == "automatic-speech-recognition", data[0]
print("        " + ", ".join(ids))
' || die "/v1/models does not name whisper-large-v3-turbo and nothing else"
ok "whisper-large-v3-turbo"

step "an unclaimed route is not published"
for path in /v1/audio/speech /v1/audio/translations /health /api/ps; do
  code=$(call -o /dev/null -w '%{http_code}' "http://$HOST$path" -H "Authorization: Bearer $KEY")
  [ "$code" = "404" ] || die "$path answered $code through the ingress, expected 404 (not routed)"
done
ok "speech, translations, health and api/ps stay inside the cluster space"

# The reason `ingress.pathType` is `Exact`. Under `Prefix`, `/v1/models` also
# routes `/v1/models/{id}` — where this engine serves a POST that downloads a
# model from Hugging Face at request time and a DELETE that `rmtree`s one.
# Offline mode and the read-only mounts refuse both (verified: 500 either way),
# but a route whose only defence is a mount flag should not be published. These
# must not reach the engine at all.
step "the model-management routes are not reachable"
for method in GET POST DELETE; do
  code=$(call -o /dev/null -w '%{http_code}' -X "$method" \
    "http://$HOST/v1/models/whisper-large-v3-turbo" -H "Authorization: Bearer $KEY")
  [ "$code" = "404" ] || die "$method /v1/models/<id> answered $code, expected 404 (not routed)"
done
# And the route that IS claimed still answers, which is what `Exact` could have
# broken.
code=$(call -o /dev/null -w '%{http_code}' "http://$HOST/v1/models" -H "Authorization: Bearer $KEY")
[ "$code" = "200" ] || die "/v1/models answered $code after narrowing the path type"
ok "GET, POST and DELETE on /v1/models/<id> are 404; /v1/models itself is 200"

printf '\n\033[1mAll checks passed.\033[0m\n'
