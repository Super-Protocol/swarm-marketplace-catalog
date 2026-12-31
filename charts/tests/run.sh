#!/usr/bin/env bash
#
# Chart tests: lint, then render every case in cases.tsv and diff it against the
# golden of the same name.
#
#   charts/tests/run.sh            # lint + render + diff
#   UPDATE=1 charts/tests/run.sh   # rewrite the goldens after an intended change
#
# Run from anywhere; paths are resolved against the repository root.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# One release name and namespace per listing. Neither reaches an object name in
# these charts — they are chosen so the rendered labels say which listing a
# golden belongs to, and nothing more.
#
# `analyst` is the release name for every conversational-analyst chart on purpose, and not
# only for the label: those charts address one another by `<release>-<subchart>` and the
# listing resolves the same names through `{{ components.agent.release }}`, so a golden taken
# under a different release name would not be the deployment anybody gets.
#
# `cohort-agent` is the other exception, and for the same reason read the other way round. Its
# chart templates object names from the release, and the marketplace names a component's release
# `<listing name>-<component name>` — which for a listing whose one component carries the
# listing's own name is `cohort-agent-cohort-agent`. That string is what the listing's
# `evidence.exclude` entries are compared against, by exact match, so a golden taken under
# `cohort-agent` would record object names no deployment produces (the analyst shipped exactly
# that mistake, SUP-823).
release_for()   { case "$1" in cohort-agent) printf 'cohort-agent-cohort-agent' ;; organization-identity) printf 'organization-identity-identity' ;; confidential-s3) printf 'cs3' ;; confidential-clinical-documentation) printf 'ccd' ;; rapids-singlecell-notebook) printf 'sc' ;; transaction-model-notebook) printf 'tfm' ;; text-embeddings-server|milvus-standalone|confidential-rag) printf 'rag' ;; confidential-vulnerability-analysis) printf 'va' ;; patroni-postgresql) printf 'pg' ;; swarm-model-server) printf 'ms' ;; swarm-speech-server) printf 'ss' ;; swarm-doc-ingest) printf 'di' ;; conversational-analyst-*) printf 'analyst' ;; *) printf 'cr' ;; esac; }
namespace_for() { case "$1" in cohort-agent) printf 'cohort-agent' ;; organization-identity) printf 'organization-identity' ;; confidential-s3) printf 'confidential-s3' ;; confidential-clinical-documentation) printf 'clinical-doc' ;; rapids-singlecell-notebook) printf 'single-cell' ;; transaction-model-notebook) printf 'transaction-model' ;; text-embeddings-server|milvus-standalone|confidential-rag) printf 'confidential-rag' ;; confidential-vulnerability-analysis) printf 'vuln-analysis' ;; patroni-postgresql) printf 'patroni' ;; swarm-model-server) printf 'model-server' ;; swarm-speech-server) printf 'speech-server' ;; swarm-doc-ingest) printf 'doc-ingest' ;; conversational-analyst-*) printf 'conversational-analyst' ;; *) printf 'confidential-router' ;; esac; }

RELEASE=cr
NAMESPACE=confidential-router
CHARTS=(confidential-router-api confidential-router-litellm confidential-router-ollama confidential-router-ui confidential-s3 patroni-postgresql swarm-model-server swarm-speech-server rapids-singlecell-notebook transaction-model-notebook swarm-doc-ingest
        conversational-analyst-platform conversational-analyst-embeddings conversational-analyst-identity conversational-analyst-agent conversational-analyst-gateway conversational-analyst-grounding
        text-embeddings-server milvus-standalone confidential-rag confidential-vulnerability-analysis
        confidential-clinical-documentation cohort-agent organization-identity)

update="${UPDATE:-}"
failures=0

note() { printf '\n\033[1m%s\033[0m\n' "$*"; }
pass() { printf '  ok    %s\n' "$*"; }
fail() { printf '  FAIL  %s\n' "$*"; failures=$((failures + 1)); }

# Only the documents the case's own chart produced. A subchart's output is a
# contract of its own — the vendor's, or in `patroni-postgresql`'s case this
# repository's but under its own goldens — and bumping one would otherwise rewrite
# every golden that installs it. What the seam between the two looks like is checked
# below, against named fields rather than a whole render.
own_documents() {
  awk -v prefix="$1/templates/" '
    BEGIN { keep = 0; block = "" }
    /^---$/ {
      if (keep && block != "") printf "---\n%s", block
      block = ""; keep = 0; next
    }
    {
      block = block $0 "\n"
      if (substr($0, 1, 10) == "# Source: ") keep = (index(substr($0, 11), prefix) == 1)
    }
    END { if (keep && block != "") printf "---\n%s", block }
  '
}

note "Dependencies"
for chart in "${CHARTS[@]}"; do
  if [ -f "charts/$chart/Chart.lock" ]; then
    helm dependency build "charts/$chart" >/dev/null
    pass "$chart"
  fi
done

note "helm lint"
for chart in "${CHARTS[@]}"; do
  values=""
  case "$chart" in
    confidential-router-api) values="charts/tests/cases/api-one-model.yaml" ;;
    confidential-router-litellm) values="charts/tests/cases/litellm-one-model.yaml" ;;
    confidential-router-ollama) values="charts/tests/cases/ollama-one-model.yaml" ;;
    confidential-router-ui) values="charts/tests/cases/ui-default.yaml" ;;
    confidential-s3) values="charts/tests/cases/s3-default.yaml" ;;
    patroni-postgresql) values="charts/tests/cases/patroni-default.yaml" ;;
    swarm-model-server) values="charts/tests/cases/model-server-llama.yaml" ;;
    swarm-speech-server) values="charts/tests/cases/speech-whisper-turbo.yaml" ;;
    rapids-singlecell-notebook) values="charts/tests/cases/single-cell-default.yaml" ;;
    transaction-model-notebook) values="charts/tests/cases/transaction-model-default.yaml" ;;
    swarm-doc-ingest) values="charts/tests/cases/doc-ingest-component.yaml" ;;
    conversational-analyst-platform) values="charts/tests/cases/analyst-platform.yaml" ;;
    conversational-analyst-embeddings) values="charts/tests/cases/analyst-embeddings.yaml" ;;
    conversational-analyst-identity) values="charts/tests/cases/analyst-identity.yaml" ;;
    conversational-analyst-agent) values="charts/tests/cases/analyst-agent.yaml" ;;
    conversational-analyst-gateway) values="charts/tests/cases/analyst-gateway.yaml" ;;
    conversational-analyst-grounding) values="charts/tests/cases/analyst-grounding.yaml" ;;
    text-embeddings-server) values="charts/tests/cases/rag-embeddings.yaml" ;;
    milvus-standalone) values="charts/tests/cases/rag-vectors.yaml" ;;
    confidential-rag) values="charts/tests/cases/rag-stack.yaml" ;;
    confidential-vulnerability-analysis) values="charts/tests/cases/vuln-analysis-stack.yaml" ;;
    confidential-clinical-documentation) values="charts/tests/cases/clinical-doc-stack.yaml" ;;
    cohort-agent) values="charts/tests/cases/cohort-agent-listing.yaml" ;;
    organization-identity) values="charts/tests/cases/organization-identity.yaml" ;;
  esac
  if output=$(helm lint "charts/$chart" --values "$values" 2>&1); then
    pass "$chart"
  else
    fail "$chart"
    printf '%s\n' "$output" | sed 's/^/        /'
  fi
done

# The model server has a second values shape — `engines`, several models on one
# card — and lint is per values file, so the shape the loop above does not reach
# is linted here rather than being covered by the golden alone.
if output=$(helm lint charts/swarm-model-server \
      --values charts/tests/cases/model-server-two-engines.yaml 2>&1); then
  pass "swarm-model-server (engines)"
else
  fail "swarm-model-server (engines)"
  printf '%s\n' "$output" | sed 's/^/        /'
fi

# And the component shape — a preset instead of a hand-written model block, and
# no ingress at all — which is a third set of values and therefore a third lint.
if output=$(helm lint charts/swarm-model-server \
      --values charts/tests/cases/model-server-component.yaml 2>&1); then
  pass "swarm-model-server (component)"
else
  fail "swarm-model-server (component)"
  printf '%s\n' "$output" | sed 's/^/        /'
fi

# The notebook's two other shapes: no dataset attached, and no ingress at all.
# Both are linted rather than only goldened, because the validations that fire
# with an ingress on — a hostname, a token — are exactly the ones the component
# shape does not have.
for shape in unbound component; do
  if output=$(helm lint charts/rapids-singlecell-notebook \
        --values "charts/tests/cases/single-cell-$shape.yaml" 2>&1); then
    pass "rapids-singlecell-notebook ($shape)"
  else
    fail "rapids-singlecell-notebook ($shape)"
    printf '%s\n' "$output" | sed 's/^/        /'
  fi
done

# The workbench's two other shapes, for the same reason as the single-cell ones
# above: the validations that fire with an ingress on — a hostname, a token — are
# exactly the ones the component shape does not have, and the unbound shape is
# the one a tenant who uploads an extract gets.
for shape in unbound component; do
  if output=$(helm lint charts/transaction-model-notebook \
        --values "charts/tests/cases/transaction-model-$shape.yaml" 2>&1); then
    pass "transaction-model-notebook ($shape)"
  else
    fail "transaction-model-notebook ($shape)"
    printf '%s\n' "$output" | sed 's/^/        /'
  fi
done

note "helm template goldens"
while IFS=$'\t' read -r name chart repo version; do
  case "$name" in ''|\#*) continue ;; esac
  values="charts/tests/cases/$name.yaml"
  golden="charts/tests/golden/$name.yaml"

  release="$(release_for "$chart")"
  namespace="$(namespace_for "$chart")"

  if [ -n "${repo:-}" ]; then
    rendered=$(helm template "$release" "$chart" --repo "$repo" --version "$version" \
      --namespace "$namespace" --values "$values" 2>&1) || { fail "$name (render)"; printf '%s\n' "$rendered" | sed 's/^/        /'; continue; }
  else
    rendered=$(helm template "$release" "charts/$chart" \
      --namespace "$namespace" --values "$values" 2>&1) || { fail "$name (render)"; printf '%s\n' "$rendered" | sed 's/^/        /'; continue; }
  fi
  # bcrypt salts are random on every render (htpasswd in a Secret), so mask the hash.
  filtered=$(printf '%s\n' "$rendered" | own_documents "$chart" \
    | sed -E 's/\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}/<bcrypt>/g')

  # A chart that renders only its subcharts' documents has nothing of its own to golden —
  # `conversational-analyst-agent` is entirely values over the vendored `aivo` chart. Saying
  # so is better than an empty golden file nobody can read a meaning into; what matters about
  # that chart's output is checked by `analyst_config.py` below.
  if [ -z "$(printf '%s' "$filtered" | tr -d '[:space:]')" ]; then
    rm -f "$golden"
    pass "$name (no documents of its own; see analyst_config.py)"
    continue
  fi

  if [ -n "$update" ]; then
    printf '%s' "$filtered" > "$golden"
    pass "$name (written)"
  elif [ ! -f "$golden" ]; then
    fail "$name (no golden; run UPDATE=1 charts/tests/run.sh)"
  elif diff -u "$golden" <(printf '%s' "$filtered") > /tmp/chart-golden-diff.$$ 2>&1; then
    pass "$name"
  else
    fail "$name"
    sed 's/^/        /' /tmp/chart-golden-diff.$$
  fi
  rm -f /tmp/chart-golden-diff.$$
done < charts/tests/cases.tsv

# A cluster space carries a LimitRange with a 100m / 128Mi floor and a
# request/limit ratio of 1, so a container asking for less — or asking for
# nothing, and being handed a 2:1 pair by the same LimitRange — is refused at
# admission and the pod never exists. Nothing in a golden diff says that; the
# render looks perfect and the deployment reads as "the app is broken" (SUP-238).
# An image in the manifests that the listing does not declare refuses the whole deployment,
# and a digest bumped in one file and not the other advertises a pin the cluster never pulls.
# Six components, each probed with its own case values, because an image a chart renders only
# on one path is invisible on the others.
note "every image the analyst renders is declared by its listing"
analyst_images() {
  if output=$(python3 charts/tests/declared_images.py conversational-analyst "$1" "$2" "charts/tests/cases/$3.yaml"); then
    printf '%s\n' "$output"
  else
    printf '%s\n' "$output"
    fail "charts/tests/declared_images.py $1"
  fi
}
analyst_images platform   conversational-analyst-platform   analyst-platform
analyst_images embeddings conversational-analyst-embeddings analyst-embeddings
analyst_images identity   conversational-analyst-identity   analyst-identity
analyst_images agent      conversational-analyst-agent      analyst-agent
analyst_images gateway    conversational-analyst-gateway    analyst-gateway
analyst_images grounding  conversational-analyst-grounding  analyst-grounding

# `resources.maxPod` is what the cloud requires ONE node to be able to hold, and the LimitRange
# `max` of the space. Declared below the heaviest pod the charts render, the pod is placed on a
# node that cannot hold it or refused at admission — and neither reads as a resource declaration
# that was wrong. `limitrange.py` above checks the same manifests per container; this is the same
# arithmetic per POD, which is the unit the cloud schedules (SUP-824).
note "the heaviest pod the analyst renders is within the maxPod its listing declares"
if output=$(python3 charts/tests/max_pod.py conversational-analyst \
      platform:conversational-analyst-platform:analyst-platform \
      embeddings:conversational-analyst-embeddings:analyst-embeddings \
      identity:conversational-analyst-identity:analyst-identity \
      agent:conversational-analyst-agent:analyst-agent \
      gateway:conversational-analyst-gateway:analyst-gateway \
      grounding:conversational-analyst-grounding:analyst-grounding); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/max_pod.py conversational-analyst"
fi

# `evidence.expectedDigest` promises that every deployment of a version attests the same thing,
# and by default none of them do: the namespace, the hostname and the consumer's own identity all
# reach the rendered objects. 4.0.0 declares ten exclusions for that; this is what checks they are
# enough. Every component, because an exclusion is per object and a listing deploys six charts.
#
# The analyst's exclusions are almost all on objects rendered by VENDORED charts — bitnami's
# Keycloak ConfigMap, the vendored Redis StatefulSet, the aivo config Deployment — which cannot
# carry an annotation, so they are declared in the definition and the marketplace stamps them on.
# `evidence_drift.py` honours that path as well as the chart's own annotation; see the note beside
# `exclusions` in it.
note "two consumers of the analyst listing attest the same snapshot"
analyst_drift() {
  if output=$(python3 charts/tests/evidence_drift.py "conversational-analyst-$1" \
      "charts/tests/cases/analyst-$1.yaml" conversational-analyst "${@:2}"); then
    printf '%s\n' "$output" | sed "s/\$/ ($1)/"
  else
    printf '%s\n' "$output"
    fail "charts/tests/evidence_drift.py conversational-analyst-$1"
  fi
}
analyst_drift platform
analyst_drift embeddings
# The consumer's own identity varies too, not only the hostname. This is the one component any
# of `consumer.*` reaches — the deploying person's address and name, and the organisation the
# marketplace names the first tenant after — and varying only the hostname is exactly how
# `confidential-router` published the deployer's address for four versions with this check green
# (SUP-241). It passes because those values reach the bootstrap Secret, whose contents the
# canonical rules strip; render one of them into the attested ConfigMap instead and this case
# fails naming the field.
analyst_drift identity \
  'appHostname={t}.conf-apps.superprotocol.dev' \
  'demoUser.email=deployer-{t}@example.test' \
  'demoUser.username=deployer-{t}@example.test' \
  'demoUser.firstName=Deployer-{t}' \
  'organizations[0].name=Org-{t}' \
  'organizations[0].alias=org-{t}'
# The generated credentials vary too, not only the hostname. The agent's overlay Secret holds
# three of them (`modelApiKey`, `embeddingsApiKey`, `internalSecret`), the marketplace generates
# each one per deployment, and the chart hashes the Secret into `checksum/config-overlay` to roll
# the pods when it changes. Holding them constant here is what let 4.0.1 ship with that field
# unexcluded and no check complaining: the value the listing says varies in every deployment was
# the one value this case kept the same (SUP-823).
analyst_drift agent 'aivo.config.configOverlay.ANALYST_MODEL_API_KEY=SECRET-{t}'
analyst_drift gateway 'appHostname={t}.conf-apps.superprotocol.dev'
analyst_drift grounding

# The agent's configuration is a ConfigMap the cloud digests and publishes. What must be in
# it, what must not, and why a golden cannot answer either question: see the file.
note "the agent's configuration is attested, and carries no credential and no hostname"
if output=$(python3 charts/tests/analyst_config.py charts/tests/cases/analyst-agent.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  failures=$((failures + 1))
fi

# `consumer.*` reaches the analyst through the realm bootstrap — the deploying person's own
# name and address, which until 4.0.0 were rendered into a ConfigMap and published with it.
# Two components now take one: identity creates the tenant from the deploying organisation's
# slug, and grounding is told the same slug so it works in that tenant rather than in
# whichever one Keycloak lists first (SUP-711). Both are probed, because the question is not
# where the value comes from but whether it lands in an object the cloud attests.
note "no attested manifest of the analyst carries a literal naming the consumer"
if output=$(python3 charts/tests/consumer_fields.py conversational-analyst \
      conversational-analyst-identity=charts/tests/cases/analyst-identity.yaml \
      conversational-analyst-grounding=charts/tests/cases/analyst-grounding.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  failures=$((failures + 1))
fi

# A one-line mitigation that a list in the definition can silently drop, for a pre-auth RCE
# against the component every sign-in goes through. See the file.
note "the analyst's Keycloak runs with the Base64 intrinsic off"
# The grounding Job acts as the installation administrator, selected by NAME.
# It used to take whichever member Keycloak listed first, and the model registry
# is installation-scoped — so a tenant with a second member who sorted ahead of
# the administrator made the Job fail its first call and ground nothing, with
# nothing in the evidence or the cloud's API to say so (SUP-909). The case the
# test covers is that one: two members, administrator second.
note "the grounding Job acts as the administrator, by name"
if output=$(python3 charts/tests/grounding_subject.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/grounding_subject.py"
fi

if output=$(python3 charts/tests/keycloak_jvm.py conversational-analyst \
      charts/tests/cases/analyst-identity.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  failures=$((failures + 1))
fi

note "every image the single-cell listing renders is declared by its listing"
if output=$(python3 charts/tests/declared_images.py confidential-single-cell-analysis \
      workspace rapids-singlecell-notebook charts/tests/cases/single-cell-default.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/declared_images.py confidential-single-cell-analysis"
fi

note "the heaviest pod the single-cell listing renders is within its declared maxPod"
if output=$(python3 charts/tests/max_pod.py confidential-single-cell-analysis \
      workspace:rapids-singlecell-notebook:single-cell-default); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/max_pod.py confidential-single-cell-analysis"
fi

note "two consumers of the single-cell listing attest the same snapshot"
if output=$(python3 charts/tests/evidence_drift.py rapids-singlecell-notebook \
      charts/tests/cases/single-cell-default.yaml confidential-single-cell-analysis \
      'hostname={t}.conf-apps.superprotocol.dev' \
      'token=SIGNIN-{t}'); then
  # The binding is deliberately not varied here: `helm --set` cannot carry a JSON
  # document, and a Secret's values are dropped from the snapshot before this
  # check ever sees them. What attaching a dataset does to the render is asked
  # directly, against the two goldens, below.
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py rapids-singlecell-notebook"
fi

# The property the listing's `expectedDigest` rests on, and the one no other check
# here would notice: attaching a dataset must change nothing the cloud digests.
# Everything the binding touches is in the Secret, whose values are lifted out
# before the snapshot is taken — so a patch that ever put a connection into an
# env value, a ConfigMap or an argument would make the declared digest a property
# of whether somebody attached data, and the gate would then refuse exactly the
# deployments that mounted gated data.
# The defect that CrashLoopBackOff'd the first real deployment of this chart,
# with its whole attested environment already installed. See the file.
note "the workspace loader survives every binding shape the marketplace renders"
if output=$(python3 charts/tests/single_cell_workspace.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/single_cell_workspace.py"
fi

note "attaching a dataset changes nothing outside the Secret"
strip_secret() {
  python3 - "$1" <<'PYEOF'
import pathlib
import sys

documents = pathlib.Path(sys.argv[1]).read_text().split('\n---\n')
print('\n---\n'.join(d for d in documents if 'kind: Secret' not in d))
PYEOF
}
if diff -u <(strip_secret charts/tests/golden/single-cell-default.yaml) \
            <(strip_secret charts/tests/golden/single-cell-unbound.yaml) >/tmp/sc-bind-diff.$$ 2>&1; then
  pass "bound and unbound renders differ in the Secret alone"
else
  fail "bound and unbound renders differ outside the Secret"
  sed 's/^/        /' /tmp/sc-bind-diff.$$
fi
rm -f /tmp/sc-bind-diff.$$

note "every image the transaction-model listing renders is declared by its listing"
if output=$(python3 charts/tests/declared_images.py confidential-transaction-model \
      workbench transaction-model-notebook charts/tests/cases/transaction-model-default.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/declared_images.py confidential-transaction-model"
fi

note "the heaviest pod the transaction-model listing renders is within its declared maxPod"
if output=$(python3 charts/tests/max_pod.py confidential-transaction-model \
      workbench:transaction-model-notebook:transaction-model-default); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/max_pod.py confidential-transaction-model"
fi

note "two consumers of the transaction-model listing attest the same snapshot"
if output=$(python3 charts/tests/evidence_drift.py transaction-model-notebook \
      charts/tests/cases/transaction-model-default.yaml confidential-transaction-model \
      'hostname={t}.conf-apps.superprotocol.dev' \
      'token=SIGNIN-{t}'); then
  # The binding is deliberately not varied here, as in the single-cell case:
  # `helm --set` cannot carry a JSON document, and a Secret's values are dropped
  # from the snapshot before this check ever sees them. What attaching a dataset
  # does to the render is asked directly, against the two goldens, below.
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py transaction-model-notebook"
fi

# The column mapping, the binding shapes and the vocabulary-coverage check are
# the whole of this listing's port, and not one of them is visible in a render.
# See the file.
note "the workbench loader maps a tenant's columns and refuses data the checkpoint cannot read"
if output=$(python3 charts/tests/transaction_workspace.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/transaction_workspace.py"
fi

note "attaching a transaction table changes nothing outside the Secret"
if diff -u <(strip_secret charts/tests/golden/transaction-model-default.yaml) \
            <(strip_secret charts/tests/golden/transaction-model-unbound.yaml) >/tmp/tfm-bind-diff.$$ 2>&1; then
  pass "bound and unbound renders differ in the Secret alone"
else
  fail "bound and unbound renders differ outside the Secret"
  sed 's/^/        /' /tmp/tfm-bind-diff.$$
fi
rm -f /tmp/tfm-bind-diff.$$

note "organization-identity: the client and the access token the bootstrap makes"
if output=$(helm template organization-identity-identity charts/organization-identity -n organization-identity \
      -f charts/tests/cases/organization-identity.yaml | python3 charts/tests/identity_realm.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/identity_realm.py"
fi

note "every rendered container clears a cluster space's LimitRange"
if output=$(python3 charts/tests/limitrange.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/limitrange.py"
fi

# Admissible and able to start are not the only two questions: a manifest also has to be
# WRITABLE. Server-side apply refuses a pod spec that carries one key twice, and that is how
# the cloud reconfigures a live deployment — so a duplicate renders, lints, diffs, boots and
# digests cleanly, and then makes `unpublish -> reconfigure -> publish` impossible on a stand
# that is already published. See the file; it is the defect SUP-899 fixed.
note "no rendered pod spec defines the same key twice"
if output=$(python3 charts/tests/duplicate_keys.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/duplicate_keys.py"
fi

# Admissible is not the same as able to start, and nothing here used to ask the second
# question: 4.0.2 passed every check in this file and five of its fifteen workloads never ran.
# Three containers, three facts, each one found on a cluster rather than in a render (SUP-711).
note "the three containers that could not start are each guarded by the fact that broke them"
if output=$(python3 charts/tests/analyst_boot.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/analyst_boot.py"
fi

# The two charts are installed separately and have to be given the same list.
# Nothing enforces that at deploy time, so it is enforced here: the router's
# `litellmModel` and the proxy's `model_name` are one string, and a golden pair
# that disagreed would mean the router advertising a model nothing serves.
note "api and litellm agree on the model names"
for pair in one-model three-models; do
  router=$(grep -o 'litellmModel: "[^"]*"' "charts/tests/golden/api-$pair.yaml" | sed 's/.*: "//; s/"$//' | sort)
  proxy=$(grep -o 'model_name: "[^"]*"' "charts/tests/golden/litellm-$pair.yaml" | sed 's/.*: "//; s/"$//' | sort)
  if [ -n "$router" ] && [ "$router" = "$proxy" ]; then
    pass "$pair ($(printf '%s' "$router" | tr '\n' ' '))"
  else
    fail "$pair: router has [$(printf '%s' "$router" | tr '\n' ' ')], proxy has [$(printf '%s' "$proxy" | tr '\n' ' ')]"
  fi
done

# Each of these is a mistake that deploys cleanly and fails in the cluster, so
# the chart has to refuse it while there is still a human looking.
note "misconfigurations are refused at render time"
refuses() {
  local label="$1"; shift
  local expected="$1"; shift
  if output=$("$@" 2>&1); then
    fail "$label (rendered instead of failing)"
  elif printf '%s' "$output" | grep -q "$expected"; then
    pass "$label"
  else
    fail "$label (failed for the wrong reason)"
    printf '%s\n' "$output" | sed 's/^/        /'
  fi
}

base_api=(helm template "$RELEASE" charts/confidential-router-api --namespace "$NAMESPACE" --values charts/tests/cases/api-one-model.yaml)

refuses "stripe billing with no credentials" "billing.stripe.secretKey" \
  "${base_api[@]}" --set billing.mode=stripe

# A sign-in link in the pod log is a sign-in link for anyone who can read logs, so
# production mode — which is every deployment of this chart unless `nodeEnv` says
# otherwise — refuses the console mailer.
refuses "the console mailer, whose links land in the pod log" "written to the log" \
  "${base_api[@]}" --set auth.magicLink.mailer=console

# The launch blocker this pair of refusals exists for (SUP-167). `mode: manual`
# mints credit from a signed link; the chart used to deploy it by default and hand
# the container NODE_ENV=development so the API would bind it.
refuses "an SMTP provider with no host" "set mail.smtp.host" \
  "${base_api[@]}" --set mail.provider=smtp

refuses "a Resend provider with no key" "set mail.resendApiKey" \
  "${base_api[@]}" --set mail.provider=resend

refuses "a mail provider the router does not have" "mail.provider must be" \
  "${base_api[@]}" --set mail.provider=sendmail

refuses "an SMTP security mode the router does not have" "mail.smtp.security must be" \
  "${base_api[@]}" --set mail.provider=smtp --set mail.smtp.host=smtp.example.com --set mail.from=no-reply@example.com --set mail.smtp.security=ssl

refuses "a provider still sending from the .local default" "no server delivers mail from a .local address" \
  "${base_api[@]}" --set mail.provider=smtp --set mail.smtp.host=smtp.example.com --set mail.from=no-reply@confidential-router.local

refuses "a provider with no sender at all" "no server delivers mail from a .local address" \
  "${base_api[@]}" --set mail.provider=smtp --set mail.smtp.host=smtp.example.com

refuses "a sender that is not an address" "mail.from is" \
  "${base_api[@]}" --set mail.provider=smtp --set mail.smtp.host=smtp.example.com --set mail.from=no-reply

refuses "manual billing, which mints credit from a signed link" "mints credit" \
  "${base_api[@]}" --set billing.mode=manual

refuses "manual billing even with nodeEnv forced back to development" "mints credit" \
  "${base_api[@]}" --set billing.mode=manual --set nodeEnv=development

refuses "Stripe billing outside production mode" "must not run in a mode" \
  "${base_api[@]}" --set billing.mode=stripe \
  --set billing.stripe.secretKey=sk_test_x --set billing.stripe.webhookSecret=whsec_x \
  --set auth.magicLink.mailer=resend --set auth.magicLink.resendApiKey=re_x \
  --set nodeEnv=development

refuses "a model name the catalogue has no entry for" "modelCatalog has no entry" \
  "${base_api[@]}" --set 'models[0]=llama3.2:4b'

refuses "the same model twice" "twice" \
  "${base_api[@]}" --set 'models[0]=llama3.2:3b' --set 'models[1]=llama3.2:3b'

refuses "the same model twice, on the proxy" "twice" \
  helm template "$RELEASE" charts/confidential-router-litellm --namespace "$NAMESPACE" \
    --set 'models[0]=llama3.2:3b' --set 'models[1]=llama3.2:3b'

# The deployment's own endpoint is rendered whatever `models` says (SUP-255), so
# a name `endpoints` does not define is not a model-less render with nothing to
# publish — it is a nil the endpoint loop dereferences.
refuses "an own endpoint the endpoints map does not define" "which endpoints does not define" \
  "${base_api[@]}" --set ownEndpoint=elsewhere

refuses "an unpinned image" "pinned by digest" \
  "${base_api[@]}" --set image.digest= --set image.tag=

refuses "the bundled database alongside an external DSN" "postgresql.enabled is true" \
  "${base_api[@]}" --set database.url=postgres://elsewhere/router

# The DSN carries `?sslmode=`, and TypeORM throws the query string away. A database
# told to require TLS therefore refuses every connection the API makes, and says so in
# a log nobody reads before deciding the API is broken.
refuses "a bundled database that requires TLS the API never negotiates" "TypeORM discards" \
  "${base_api[@]}" --set postgresql.requireSsl=true

refuses "an auth secret too short to sign with" "at least 32 characters" \
  "${base_api[@]}" --set auth.secret=short

refuses "SMTP under the legacy mailer key, which points at mail.provider" "mail.provider: smtp" \
  "${base_api[@]}" --set auth.magicLink.mailer=smtp

# Sign-in is a mailed code, OAuth or the first-sign-in token (SUP-269). With none
# of the three there is no account anybody could ever create or open — a
# deployment that renders, deploys and answers 404 to everyone.
refuses "a deployment with no mail, no OAuth app and no first-sign-in token" "no sign-in path is configured" \
  "${base_api[@]}" --set auth.magicLink.mailer=none --set auth.bootstrapToken=

refuses "a session length outside a year" "auth.sessionDays must be between 1 and 365" \
  "${base_api[@]}" --set auth.sessionDays=400

base_sc=(helm template sc charts/rapids-singlecell-notebook --namespace single-cell --values charts/tests/cases/single-cell-default.yaml)

# The image's own command starts JupyterLab with --NotebookApp.token='', so a
# published deployment with no token is a GPU and whatever data is attached to
# it handed to whoever finds the hostname.
refuses "a published notebook with no sign-in token" "token must be set" \
  "${base_sc[@]}" --set token=

refuses "an ingress with no hostname" "hostname must be set" \
  "${base_sc[@]}" --set hostname=

# A device request without the runtime class leaves the pod Pending for ever
# rather than falling back to CPU.
refuses "a GPU request with no runtime class" "gpu.runtimeClassName must be set" \
  "${base_sc[@]}" --set gpu.runtimeClassName=

# A published cluster space is frozen — no exec, no port-forward — so a
# workspace lost on a restart is a tenant's work that cannot be recovered.
refuses "a workspace on an emptyDir" "persistence.enabled must be true" \
  "${base_sc[@]}" --set persistence.enabled=false

refuses "an unpinned image" "pinned by digest" \
  "${base_sc[@]}" --set image.digest= --set image.tag=

# A URL where a hostname belongs renders `https://https://…` into the CORS list,
# which no browser origin matches: the landing page loads and quietly does
# nothing. The other two are addresses that reach the pod as one comma-separated
# variable and would match nobody once it is split.
refuses "a landing URL where a hostname belongs" "must be a hostname, not a URL" \
  "${base_api[@]}" --set invites.landingHostname=https://landing.confidential-router.example

base_tfm=(helm template tfm charts/transaction-model-notebook --namespace transaction-model --values charts/tests/cases/transaction-model-default.yaml)

# The RAPIDS base image's own command starts JupyterLab with
# --NotebookApp.token='', so a published deployment with no token is a GPU and a
# transaction history handed to whoever finds the hostname.
refuses "a published workbench with no sign-in token" "token must be set" \
  "${base_tfm[@]}" --set token=

refuses "an ingress with no hostname" "hostname must be set" \
  "${base_tfm[@]}" --set hostname=

refuses "a GPU request with no runtime class" "gpu.runtimeClassName must be set" \
  "${base_tfm[@]}" --set gpu.runtimeClassName=

refuses "a workspace on an emptyDir" "persistence.enabled must be true" \
  "${base_tfm[@]}" --set persistence.enabled=false

refuses "an unpinned image" "pinned by digest" \
  "${base_tfm[@]}" --set image.digest= --set image.tag=

# A transaction sequence is a customer, an amount, a merchant and a time. A
# deployment missing one of the four renders a workbench whose first notebook
# raises, and the parameter it is missing is named here instead.
for required in user amount merchant timestamp; do
  refuses "a deployment naming no $required column" "data.columns.$required must name a column" \
    "${base_tfm[@]}" --set "data.columns.$required="
done

refuses "an operator name where an address belongs" "not an email address" \
  "${base_api[@]}" --set 'auth.adminEmails[0]=operator'

refuses "two operator addresses in one list entry" "one address per list entry" \
  "${base_api[@]}" --set 'auth.adminEmails[0]=a@example.com\,b@example.com'

# The one address the first account is created under. A name here is a
# `POST /auth/bootstrap` that creates an account nobody can sign in to — and the
# token is spent on it, so there is no second attempt.
refuses "a bootstrap name where an address belongs" "not an email address" \
  "${base_api[@]}" --set auth.bootstrapToken=golden-test-bootstrap-token --set auth.bootstrapEmail=operator

# The attested egress (ADR-008). Each of these renders a pod that comes up and an
# egress that never works: an administrator who can register an upstream but
# never store its API key, a key that is not an AES-256 key at all, a verifier
# pulled by a tag that can move under a digest somebody pinned, and two
# processes in one network namespace told to bind the same port.
base_egress=("${base_api[@]}" --set externalEndpoints.enabled=true
  --set externalEndpoints.secretsKey=goldentestsecretskeynotarealoneAAAAAAAAAAAAA)

refuses "the egress switched on with no data key" "every registration is refused" \
  "${base_api[@]}" --set externalEndpoints.enabled=true

refuses "a data key that is not 32 bytes" "decode to exactly 32 bytes" \
  "${base_api[@]}" --set externalEndpoints.enabled=true --set externalEndpoints.secretsKey=tooshort

refuses "an unpinned egress verifier" "pinned by digest" \
  "${base_egress[@]}" --set externalEndpoints.image.digest= --set externalEndpoints.image.tag=

refuses "the egress admin API on the port the API itself listens on" "would fail to bind" \
  "${base_egress[@]}" --set externalEndpoints.adminPort=3000

# The console used to have its API origin compiled into its browser bundle, so
# this chart refused to render one pointed anywhere else and the listing was
# capped at the hostname the image was built for. The origin is resolved at run
# time now (SUP-100), and what replaced the refusal is this: the same pinned
# digest, rendered against two unrelated hostnames, follows each of them.
note "one console image serves any API origin"
console_for() {
  helm template "$RELEASE" charts/confidential-router-ui --namespace "$NAMESPACE" \
    --values charts/tests/cases/ui-default.yaml --set "apiHostname=$1" 2>&1
}
env_value() {
  printf '%s\n' "$2" | grep -A1 -- "- name: $1\$" | tail -1 | sed 's/^ *value: //; s/^"//; s/"$//'
}
# The console's two origin variables moved out of the env list and into the
# ConfigMap the evidence snapshot excludes (SUP-211), so they are read from
# `data` rather than from a `- name:` pair. The pod still gets them, through
# `envFrom`, which `charts/tests/evidence_drift.py` and the golden both hold.
config_value() {
  printf '%s\n' "$2" | grep -- "^  $1: " | tail -1 | sed "s/^  $1: //; s/^\"//; s/\"$//"
}

console_images=""
for host in api.confidential-router.example somewhere.else.example; do
  if ! rendered=$(console_for "$host"); then
    fail "console pointed at $host (render)"
    printf '%s\n' "$rendered" | sed 's/^/        /'
    continue
  fi
  origin=$(config_value ROUTER_UI_API_ORIGIN "$rendered")
  graphql=$(config_value ROUTER_UI_GRAPHQL_HTTP "$rendered")
  console_images="$console_images$(printf '%s\n' "$rendered" | grep -o 'image: .*' | head -1)
"
  if [ "$origin" = "https://$host" ] && [ "$graphql" = "https://$host/graphql" ]; then
    pass "console pointed at $host"
  else
    fail "console pointed at $host: origin [$origin], graphql [$graphql]"
  fi
done

if [ "$(printf '%s' "$console_images" | sort -u | wc -l)" = "1" ]; then
  pass "one image reference for both ($(printf '%s' "$console_images" | sort -u | sed 's/image: //'))"
else
  fail "the two renders pulled different images: $(printf '%s' "$console_images" | tr '\n' ' ')"
fi

# The three settings a launch needs, each of which was missing from a real
# deployment and broke something the campaign depended on (SUP-154). A golden diff
# would catch a change to any of them, but not the property that matters: which
# object each one lands in. The rendered config is attested and readable inside the
# published evidence bundle, so an operator address or an ingest key that drifted
# into it would be public — and the address would make the evidence digest a
# property of who deployed it (SUP-124).
note "a campaign deployment renders its three settings, each in the right object"
campaign=charts/tests/golden/api-campaign.yaml
config=$(sed -n '/^  router.yaml: |/,/^---$/p' "$campaign")
public=$(sed -n '/^  ROUTER_/p' "$campaign")

# The two origins and the landing URL used to be literals in `router.yaml`, which
# made the attested document — and so the evidence digest — a property of the
# hostnames the operator chose (SUP-210). They are in the excluded public
# ConfigMap now, and the attested document names them by placeholder; both halves
# are asserted, because a placeholder nothing fills is a boot the router refuses.
if printf '%s\n' "$public" | grep -q 'ROUTER_VALID_CLIENT_ORIGINS: "https://console.confidential-router.example,https://landing.confidential-router.example"'; then
  pass "validClientOrigins carries the console and the landing page, in that order"
else
  fail "ROUTER_VALID_CLIENT_ORIGINS does not carry both origins"
fi

if printf '%s\n' "$config" | grep -q 'validClientOrigins: "${ROUTER_VALID_CLIENT_ORIGINS}"'; then
  pass "the attested config refers to the origin list rather than carrying it"
else
  fail "the attested router.yaml does not refer to ROUTER_VALID_CLIENT_ORIGINS"
fi

if printf '%s\n' "$public" | grep -q 'ROUTER_LANDING_BASE_URL: "https://landing.confidential-router.example"'; then
  pass "invites.landingBaseUrl points at the landing page, not the schema default"
else
  fail "the rendered config has no landing base URL"
fi

if printf '%s\n' "$config" | grep -q 'landingBaseUrl: "${ROUTER_LANDING_BASE_URL}"'; then
  pass "the attested config refers to the landing origin rather than carrying it"
else
  fail "the attested router.yaml does not refer to ROUTER_LANDING_BASE_URL"
fi

# And the point of the whole split: no hostname of this deployment is left in the
# document the snapshot attests. A literal that came back would render, deploy and
# work, and silently make the digest a property of the hostname again.
for host in \
  api.confidential-router.example \
  console.confidential-router.example \
  landing.confidential-router.example
do
  if printf '%s\n' "$config" | grep -q -- "$host"; then
    fail "the attested router.yaml carries $host, which makes the evidence digest a property of it"
  else
    pass "$host is not in the attested router.yaml"
  fi
done

for leak in operator@confidential-router.example phc_golden_test_project_key; do
  if printf '%s\n' "$config" | grep -q -- "$leak"; then
    fail "the rendered router.yaml carries $leak, which the evidence bundle publishes"
  else
    pass "$leak is not in the rendered router.yaml"
  fi
done

# Both addresses in one variable, in the order they were given: the router splits
# a comma-separated value back into the list.
if grep -q 'admin-emails: "operator@confidential-router.example,second.operator@confidential-router.example"' "$campaign"; then
  pass "both operator addresses reach the Secret as one comma-separated value"
else
  fail "the Secret does not carry both operator addresses"
fi
if grep -q 'posthog-project-key: "phc_golden_test_project_key"' "$campaign"; then
  pass "the ingest key reaches the Secret"
else
  fail "the Secret does not carry the PostHog project key"
fi

# And the pod has to actually read them from there. A Secret nothing references is
# a deployment where all three settings are configured and none of them is applied.
for variable in CR_API_AUTH__ADMIN_EMAILS POSTHOG_PROJECT_KEY; do
  if [ "$(grep -c -- "- name: $variable\$" "$campaign")" = "2" ]; then
    pass "$variable is read from the Secret by both the server and the migration container"
  else
    fail "$variable is read $(grep -c -- "- name: $variable\$" "$campaign") time(s), expected 2"
  fi
done

# Nothing of the three is rendered for a deployment that asked for none of them:
# the router's config schema is strict, so a key an older image has never heard of
# is a boot it refuses rather than a value it ignores.
note "a deployment with no campaign renders none of it"
plain=charts/tests/golden/api-one-model.yaml
for absent in 'invites:' CR_API_AUTH__ADMIN_EMAILS POSTHOG_PROJECT_KEY admin-emails posthog-project-key; do
  if grep -q -- "$absent" "$plain"; then
    fail "api-one-model renders $absent"
  else
    pass "no $absent"
  fi
done

# The engine's credential is derived in one place and read in two: the data plane
# holds it, and the Job imports exactly it into Garage. Nothing at deploy time
# checks that the two agree, and a deployment where they do not comes up healthy
# and cannot store a byte — so it is checked here, against the rendered objects.
note "the gateway and the bootstrap Job share one engine credential"
s3_golden=charts/tests/golden/s3-default.yaml
secret_key_id=$(grep -o 'engine-access-key: "[^"]*"' "$s3_golden" | sed 's/.*: "//; s/"$//')
if [ -z "$secret_key_id" ]; then
  fail "the Secret carries no engine-access-key"
elif ! printf '%s' "$secret_key_id" | grep -qE '^GK[0-9a-f]{24}$'; then
  fail "engine-access-key is $secret_key_id, which Garage refuses: GK and 24 hex characters"
else
  pass "engine-access-key is a Garage key id ($secret_key_id)"
fi

# Both readers name the same Secret key rather than a copy of the value, which is
# what makes the paragraph above true by construction rather than by coincidence.
readers=$(grep -c 'key: engine-access-key' "$s3_golden" || true)
if [ "$readers" = "2" ]; then
  pass "the data plane and the Job read it from the same Secret key"
else
  fail "engine-access-key is read from the Secret $readers time(s), expected 2 (the gateway and the Job)"
fi

# The two hostnames are the only fields that differ between two deployments of
# this version, and the chart says so on the objects that carry them. Losing the
# annotation would not fail a render; it would quietly make every deployment
# attest a different digest.
note "both published hostnames are excluded from the evidence digest"
excluded=$(grep -c 'swarm.io/exclude-evidence-fields: "/spec/rules/0/host"' "$s3_golden" || true)
if [ "$excluded" = "2" ]; then
  pass "the console and the S3 Ingress both carry the exclusion"
else
  fail "$excluded of 2 Ingresses carry swarm.io/exclude-evidence-fields"
fi

# The engine holds every internal bucket behind a credential that may create
# buckets. A hostname in front of it would publish that.
note "only the console and the S3 endpoint are published"
hosts=$(grep -A2 '^  rules:' "$s3_golden" | grep -o 'host: .*' | sed 's/host: //; s/"//g' | sort -u | tr '\n' ' ')
if [ "$hosts" = "console.confidential-s3.example s3.confidential-s3.example " ]; then
  pass "hostnames: $hosts"
else
  fail "published hostnames are [$hosts]"
fi

# The chart's own default image references. A listing overrides all of them, so an
# empty or placeholder default is invisible to every check above — and only shows
# up as a `helm install` that refuses to render, or worse, as a chart published to
# an append-only repository with a digest nobody can pull.
note "confidential-s3 pins every image it ships by a real digest"
if output=$(python3 charts/tests/digests.py confidential-s3); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/digests.py"
fi

# What the chart rendered, as a list of objects, parsed the way a cluster parses
# it. A golden diff cannot answer this: a template that loses a `---` glues two
# objects into one document, the golden is regenerated from the same broken
# render so the diff is empty, and `helm lint` reads the merged document as the
# second object and finds nothing wrong. The cluster applies one and drops the
# other. That happened here, to the gateway's Service, and it presented as an S3
# endpoint that answered 503 through an Ingress pointing at nothing.
note "confidential-s3 renders every object it is supposed to"
if output=$(python3 charts/tests/inventory.py confidential-s3 charts/tests/cases/s3-default.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/inventory.py"
fi

# The seam between the listing and the chart, which the two-consumer render below
# cannot see: it renders the chart with fixed values, while `consumer.*` is
# resolved by the marketplace when it turns a definition into values. A consumer
# address that lands in an attested manifest as a literal renders, deploys and
# works — and makes the evidence digest a property of who deployed it. That is
# what 0.1.0 did, and a real deployment is what found it.
note "no attested object carries a consumer value as a literal"
if output=$(python3 charts/tests/consumer_fields.py confidential-s3 charts/tests/cases/s3-default.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/consumer_fields.py"
fi

# What `cli/evidence-preview.js` does on the marketplace side, done here on the
# chart: render the same version as two consumers, under two hostnames, in two
# namespaces, and fail on any field that differs and is not declared.
#
# This is the check that catches the mistake nothing else does. A hostname that
# leaks into a manifest outside an Ingress renders perfectly, deploys perfectly,
# and quietly makes every deployment of the version attest a different digest —
# so `expectedDigest` can never be declared, and nobody finds out until somebody
# tries. Exactly one field was found that way: the console's S3_PUBLIC_ENDPOINT.
note "two deployments of this version differ only where the chart says they do"
render_as() {
  helm template "$2" charts/confidential-s3 --namespace "$4" \
    --values charts/tests/cases/s3-default.yaml \
    --set "consoleHostname=console.$1.example" --set "s3Hostname=s3.$1.example" 2>&1
}
# The platform strips /metadata/namespace itself, so a difference there is not
# one this has to declare. Every other differing line has to be an exclusion.
drift_a=$(render_as a cs3 x space-a | grep -v '^  namespace:')
drift_b=$(render_as b cs3 x space-b | grep -v '^  namespace:')
declared='s3.a.example|s3.b.example|console.a.example|console.b.example'
undeclared=$(diff <(printf '%s\n' "$drift_a") <(printf '%s\n' "$drift_b") \
  | grep -E '^[<>]' | grep -vE "$declared" || true)
if [ -z "$undeclared" ]; then
  differing=$(diff <(printf '%s\n' "$drift_a") <(printf '%s\n' "$drift_b") | grep -cE '^<' || true)
  pass "$differing field(s) differ, all of them declared exclusions"
else
  fail "a field differs between two consumers and is not excluded:"
  printf '%s\n' "$undeclared" | sed 's/^/        /'
fi

# Each of those three fields has to actually carry the annotation, in the object
# that holds it. The count above would still pass if an exclusion were dropped
# and the value simply stopped varying for the wrong reason.
# Not that the annotation is present — that the pointer in it still lands on the
# field it names. It is an index into an env list, so adding a variable above
# S3_PUBLIC_ENDPOINT would leave a well-formed exclusion pointing at the wrong
# value, and nothing else in this file would notice.
if python3 - "$s3_golden" <<'PYTHON'
import sys, yaml
golden = list(yaml.safe_load_all(open(sys.argv[1])))
console = next(d for d in golden if d and d["kind"] == "Deployment"
               and d["metadata"]["name"] == "confidential-s3-console")
pointer = console["metadata"]["annotations"]["swarm.io/exclude-evidence-fields"]
node = console
for token in pointer.strip("/").split("/"):
    node = node[int(token)] if isinstance(node, list) else node[token]
env = console["spec"]["template"]["spec"]["containers"][0]["env"]
named = next(e for e in env if e["name"] == "S3_PUBLIC_ENDPOINT")
sys.exit(0 if node == named["value"] else 1)
PYTHON
then
  pass "the console's exclusion pointer resolves to its S3_PUBLIC_ENDPOINT"
else
  fail "the console's swarm.io/exclude-evidence-fields does not point at S3_PUBLIC_ENDPOINT"
fi

# And the listing has to declare the same three, because that is what the
# marketplace reads to show them beside the digest — a digest displayed next to
# "no exclusions" answers the only question that matters about it wrongly.
note "the listing declares the same exclusions the chart annotates"
listing=apps/confidential-s3/app.yaml
for field in \
  '/spec/rules/0/host' \
  '/spec/template/spec/containers/0/env/3/value'
do
  if grep -qF "$field" "$listing"; then
    pass "$field"
  else
    fail "$listing does not declare $field, which the chart excludes"
  fi
done

note "confidential-s3 refuses what would deploy cleanly and not work"
base_s3=(helm template cs3 charts/confidential-s3 --namespace confidential-s3 --values charts/tests/cases/s3-default.yaml)

refuses "one hostname for two ingresses" "must differ" \
  "${base_s3[@]}" --set s3Hostname=console.confidential-s3.example

refuses "an unpinned image" "pinned by digest" \
  "${base_s3[@]}" --set gateway.image.digest= --set gateway.image.tag=

refuses "an ingress with no class" "served by nothing" \
  "${base_s3[@]}" --set gateway.ingress.className=

refuses "a master key seed too short to derive from" "at least 32 characters" \
  "${base_s3[@]}" --set masterKey.seed=short

refuses "a master key that is not 32 bytes" "must decode to 32 bytes" \
  "${base_s3[@]}" --set masterKey.seed= --set masterKey.value=not-a-key

refuses "a master key given twice" "both set" \
  "${base_s3[@]}" --set masterKey.value=8e4f1a2b3c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f7

refuses "an engine key Garage would reject" "not a Garage key id" \
  "${base_s3[@]}" --set engine.accessKey=AKIAIOSFODNN7EXAMPLE --set engine.secretKey=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef

refuses "half an engine credential" "go together" \
  "${base_s3[@]}" --set engine.accessKey=GK0123456789abcdef01234567

refuses "no first-sign-in token" "nobody can claim the administrator account" \
  "${base_s3[@]}" --set bootstrapToken.value=

refuses "no administrator address" "must be set" \
  "${base_s3[@]}" --set api.bootstrap.adminEmail=

refuses "the bundled database alongside an external DSN" "postgresql.enabled is true" \
  "${base_s3[@]}" --set database.url=postgres://elsewhere/confidential_s3

refuses "a chunk size the gateway would reject" "between 65536 and 67108864" \
  "${base_s3[@]}" --set gateway.chunkSize=1024

# The console reads its two addresses from the environment on every request, so
# one published digest has to serve any hostname. The chart used to be the thing
# that could break that, by baking an origin into the image.
note "one console image serves any hostname"
s3_console_for() {
  helm template cs3 charts/confidential-s3 --namespace confidential-s3 \
    --values charts/tests/cases/s3-default.yaml --set "s3Hostname=$1" 2>&1
}
s3_console_images=""
for host in s3.confidential-s3.example somewhere.else.example; do
  if ! rendered=$(s3_console_for "$host"); then
    fail "console pointed at $host (render)"
    printf '%s\n' "$rendered" | sed 's/^/        /'
    continue
  fi
  endpoint=$(env_value S3_PUBLIC_ENDPOINT "$rendered")
  s3_console_images="$s3_console_images$(printf '%s\n' "$rendered" | grep -o 'image: .*console.*' | head -1)
"
  if [ "$endpoint" = "https://$host" ]; then
    pass "console endpoint for $host"
  else
    fail "console pointed at $host: S3_PUBLIC_ENDPOINT [$endpoint]"
  fi
done
if [ "$(printf '%s' "$s3_console_images" | sort -u | wc -l)" = "1" ]; then
  pass "one image reference for both"
else
  fail "the two renders pulled different console images: $(printf '%s' "$s3_console_images" | tr '\n' ' ')"
fi

# The database and the application that connects to it are two charts, and nothing at
# deploy time checks that they agree. The api chart's goldens deliberately do not
# carry the subchart's documents, so these read the composed render instead — field
# by field, because what matters is a handful of strings that have to be identical.
note "the router and its database agree on where the database is"
composed=$(helm template "$RELEASE" charts/confidential-router-api --namespace "$NAMESPACE" \
  --values charts/tests/cases/api-one-model.yaml 2>&1) || { fail "composed render"; printf '%s\n' "$composed" | sed 's/^/        /'; }

if output=$(python3 charts/tests/router_database.py <<<"$composed"); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/router_database.py"
fi

# The database half of this listing has to be the same for everybody, or no version of
# it can ever declare an `expectedDigest`. This asks only about that half, by name: the
# api half is a question of its own, and `evidence_drift.py` below asks it with the
# chart's declared exclusions taken into account.
note "the database attests the same thing for every consumer"
if output=$(python3 charts/tests/database_drift.py confidential-router-api charts/tests/cases/api-one-model.yaml postgresql); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/database_drift.py"
fi

# Same reasoning as confidential-s3's: a golden diff cannot see a lost `---`, and the
# database is the component where an object silently not being applied is a database
# that comes up and cannot elect anybody.
note "confidential-router-api renders every object it is supposed to, database included"
if output=$(python3 charts/tests/inventory.py confidential-router-api charts/tests/cases/api-one-model.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/inventory.py confidential-router-api"
fi

# The component image list is the render path's one fail-closed gate: an image in
# the manifests that the listing does not declare refuses the whole deployment,
# and a digest bumped in one file and not the other is a listing advertising a
# pin the cluster never pulls. Neither is visible to a golden diff — `helm
# template` does not read app.yaml — and the second container ADR-008 adds is
# exactly the shape of change that walks into it.
note "the listing declares every image its charts render, with the same digest"
declared_images() {
  if output=$(python3 charts/tests/declared_images.py confidential-router "$1" "$2" "charts/tests/cases/$3.yaml"); then
    printf '%s\n' "$output" | sed "s/\$/ ($1)/"
  else
    printf '%s\n' "$output"
    fail "charts/tests/declared_images.py $1"
  fi
}
declared_images router-api confidential-router-api api-external-endpoints
declared_images router-ui confidential-router-ui ui-default
declared_images litellm confidential-router-litellm litellm-one-model
declared_images ollama confidential-router-ollama ollama-gpu

# The local inference stack is optional from listing 0.13.0 (SUP-245): an empty
# `models` selection deploys no model server and no proxy, and the router serves
# only the external endpoints an administrator registers. The listing cannot skip
# a component — the specification has no `when:` on one and forbids an array in a
# condition — so the two charts decide it themselves, and each has two shapes.
note "the local inference stack renders all of itself or none of itself"
inventory_shape() {
  if output=$(python3 charts/tests/inventory.py "$1" "charts/tests/cases/$2.yaml" "$3"); then
    printf '%s\n' "$output" | sed "s/\$/ ($2)/"
  else
    printf '%s\n' "$output"
    fail "charts/tests/inventory.py $1 $2"
  fi
}
inventory_shape confidential-router-ollama ollama-one-model confidential-router-ollama
inventory_shape confidential-router-ollama ollama-gpu confidential-router-ollama
inventory_shape confidential-router-ollama ollama-no-models confidential-router-ollama:none
inventory_shape confidential-router-litellm litellm-three-models confidential-router-litellm
inventory_shape confidential-router-litellm litellm-no-models confidential-router-litellm:none

# And the four components together, as the listing renders them with the form
# left as it arrives: api, console, database and egress, and nothing else running.
note "a router with no built-in model runs the API, the console, the database and the egress — nothing else"
if output=$(python3 charts/tests/local_stack.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/local_stack.py"
fi

# The scan below reads the router's controllers as text, and its one unacceptable
# failure is the silent one: a route it cannot read used to be a route it did not
# report, which reads as every route named. `@Post([A, B])` was that miss for the
# console ingest (SUP-482), so every decorator shape is exercised against fixture
# controllers here — each one either read or reported.
note "the route scan reads every decorator shape, or says which it cannot"
if output=$(python3 charts/tests/route_decorators.py 2>&1); then
  pass "$(printf '%s' "$output" | tail -1)"
else
  fail "charts/tests/route_decorators.py"
  printf '%s\n' "$output" | sed 's/^/        /'
fi

# A controller answers in-process whatever its prefix is; on a deployment it
# answers only if the Ingress routes that prefix. The export/import and codes CSV
# routes shipped without theirs and were a 404 from nginx everywhere (SUP-275).
note "every route the router API serves is published or kept inside, on purpose"
if output=$(python3 charts/tests/api_routes.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/api_routes.py"
fi

refuses "a model name a shell would read as more than one word" "is not an Ollama model name" \
  helm template "$RELEASE" charts/confidential-router-ollama --namespace "$NAMESPACE" \
    --set 'models[0]=llama3.2:3b; rm -rf /'

refuses "the same model twice, on the model server" "twice" \
  helm template "$RELEASE" charts/confidential-router-ollama --namespace "$NAMESPACE" \
    --set 'models[0]=llama3.2:3b' --set 'models[1]=llama3.2:3b'

# The egress is two containers that have to agree about one file and one port,
# and nothing in a cluster would say so: a sidecar watching a path router-api
# never writes waits for a configuration for ever, serving nothing, with both
# containers Ready. Checked on the rendered objects rather than on the values,
# because the mount point is derived and the agreement is what matters.
note "the egress sidecar and the API agree on the file and the socket between them"
if output=$(python3 - charts/tests/golden/api-external-endpoints.yaml <<'PYTHON'
import sys, yaml

golden = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
deployment = next(d for d in golden if d["kind"] == "Deployment")
pod = deployment["spec"]["template"]["spec"]
api = next(c for c in pod["containers"] if c["name"] == "router-api")
sidecar = next(c for c in pod["containers"] if c["name"] == "gatekeeper")
config = yaml.safe_load(
    next(d for d in golden if d["kind"] == "ConfigMap" and d["metadata"]["name"] == "confidential-router-api")["data"][
        "router.yaml"
    ].replace("${", "placeholder-").replace("}", "")
)

failures = []
rendered = config["externalEndpoints"]["configFile"]
watched = next(e["value"] for e in sidecar["env"] if e["name"] == "GATEKEEPER_CONFIG")
if rendered != watched:
    failures.append(f"router-api renders {rendered} and the sidecar watches {watched}")
else:
    print(f"  ok    both name {rendered}")

shared = {
    container["name"]: next(
        (m["mountPath"] for m in container.get("volumeMounts", []) if m["name"] == "gatekeeper-config"), None
    )
    for container in pod["containers"]
}
directory = rendered.rsplit("/", 1)[0]
for name, path in shared.items():
    if path != directory:
        failures.append(f"{name} mounts the shared volume at {path}, not {directory}")
if not failures:
    print(f"  ok    both mount the shared emptyDir at {directory}")

volume = next((v for v in pod["volumes"] if v["name"] == "gatekeeper-config"), None)
if volume is None or "emptyDir" not in volume:
    failures.append("the shared volume is not an emptyDir")
else:
    print("  ok    the shared volume is an emptyDir, so nothing of it outlives the pod")

# The listeners are loopback-only, which is what makes them need no Service and
# no NetworkPolicy. A containerPort would advertise a reachability that is not
# there, and the admin API answers verdicts to whoever reaches it.
if sidecar.get("ports"):
    failures.append(f"the sidecar declares ports {sidecar['ports']}, and every listener it opens is on loopback")
else:
    print("  ok    the sidecar publishes no port")

admin = config["externalEndpoints"]["adminListen"]
if not admin.startswith("127.0.0.1:"):
    failures.append(f"the admin API is told to listen on {admin}, which is not loopback")
else:
    print(f"  ok    the admin API is loopback-only ({admin})")

if sidecar["securityContext"].get("runAsUser") != 65532 or not sidecar["securityContext"]["readOnlyRootFilesystem"]:
    failures.append("the sidecar is not the image's non-root uid on a read-only root filesystem")
else:
    print("  ok    the sidecar runs as 65532 on a read-only root filesystem")

# router-api writes the rendered configuration 0640, owned by its own uid and
# gid. A sidecar with a group of its own can see that file and cannot open it,
# which is an egress that serves nothing with both containers Ready — so the
# group has to be the pod's, which is the API's.
pod_group = pod["securityContext"]["runAsGroup"]
if sidecar["securityContext"].get("runAsGroup", pod_group) != pod_group:
    failures.append(
        f"the sidecar runs as group {sidecar['securityContext']['runAsGroup']} and the file it reads is "
        f"group {pod_group}, mode 0640: it could not open it"
    )
else:
    print(f"  ok    the sidecar shares the writer's group ({pod_group}), which 0640 requires")

# The API container has to be able to write what the sidecar reads.
api_mount = next(m for m in api["volumeMounts"] if m["name"] == "gatekeeper-config")
if api_mount.get("readOnly"):
    failures.append("router-api mounts the shared volume read-only, and it is the process that renders the file")
else:
    print("  ok    router-api mounts it writable and the sidecar read-only")

for failure in failures:
    print(f"  FAIL  {failure}")
sys.exit(1 if failures else 0)
PYTHON
); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "the egress sidecar and the API do not agree"
fi

# The one reversible credential this deployment holds. `router.yaml` is attested
# and published inside the evidence bundle, so a data key written there would be
# handed out with it — along with every upstream credential it opens (SUP-124,
# ADR-008 §6).
note "the upstream-key envelope reaches the pod from the Secret, never from the attested config"
egress_golden=charts/tests/golden/api-external-endpoints.yaml
egress_key=goldentestsecretskeynotarealoneAAAAAAAAAAAAA
egress_config=$(sed -n '/^  router.yaml: |/,/^---$/p' "$egress_golden")

if printf '%s\n' "$egress_config" | grep -q -- "$egress_key"; then
  fail "the attested router.yaml carries the upstream-key envelope, which the evidence bundle publishes"
else
  pass "no data key in the attested router.yaml"
fi
if grep -q "secrets-key: \"$egress_key\"" "$egress_golden"; then
  pass "the data key reaches the Secret"
else
  fail "the Secret does not carry secrets-key"
fi
if [ "$(grep -c -- '- name: CR_API_SECRETS_KEY$' "$egress_golden")" = "2" ]; then
  pass "CR_API_SECRETS_KEY is read from the Secret by both the server and the migration container"
else
  fail "CR_API_SECRETS_KEY is read $(grep -c -- '- name: CR_API_SECRETS_KEY$' "$egress_golden") time(s), expected 2"
fi

# And none of it for a deployment that did not ask: the router's config schema is
# strict, so `externalEndpoints` on an image that predates ADR-008 is a boot
# refusal rather than a key it ignores.
note "a deployment with the egress off renders none of it"
for absent in 'externalEndpoints:' CR_API_SECRETS_KEY secrets-key gatekeeper-config; do
  if grep -q -- "$absent" charts/tests/golden/api-one-model.yaml; then
    fail "api-one-model renders $absent"
  else
    pass "no $absent"
  fi
done

note "patroni-postgresql pins every image it ships by a real digest"
if output=$(python3 charts/tests/digests.py patroni-postgresql); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/digests.py patroni-postgresql"
fi

note "patroni-postgresql renders every object it is supposed to"
if output=$(python3 charts/tests/inventory.py patroni-postgresql charts/tests/cases/patroni-default.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/inventory.py patroni-postgresql"
fi

# Each of these is a database that deploys cleanly and then loses data, or never
# comes up at all, in a way no render error would have mentioned.
note "patroni-postgresql refuses what would deploy cleanly and not be durable"
base_pg=(helm template pg charts/patroni-postgresql --namespace patroni --values charts/tests/cases/patroni-default.yaml)

refuses "synchronous replication on a single instance" "no standby for a commit" \
  "${base_pg[@]}" --set replicaCount=1

refuses "more synchronous standbys than there are instances" "cannot be its own standby" \
  "${base_pg[@]}" --set patroni.synchronousNodeCount=3

refuses "strict synchronous mode without synchronous mode" "property of synchronous replication" \
  "${base_pg[@]}" --set patroni.synchronousMode=false --set patroni.synchronousModeStrict=true

refuses "a disruption budget that permits the whole cluster" "not a budget" \
  "${base_pg[@]}" --set podDisruptionBudget.maxUnavailable=3

refuses "no replication password" "cannot stream from the leader" \
  "${base_pg[@]}" --set auth.replication.password=

refuses "an application role with no password" "auth.password is empty" \
  "${base_pg[@]}" --set auth.password=

refuses "an application role with nowhere to connect" "role is created together with the database" \
  "${base_pg[@]}" --set auth.database=

refuses "the application connecting as the superuser" "unrestricted rights" \
  "${base_pg[@]}" --set auth.username=postgres

refuses "an application role name that would have to be quoted" "lowercase letters, digits" \
  "${base_pg[@]}" --set 'auth.username=Robert");DROP'

refuses "an unpinned image" "pinned by digest" \
  "${base_pg[@]}" --set image.digest= --set image.tag=

# The DCS and the router can make the database unreachable as thoroughly as the
# database can, and each of these is a way of doing it that renders perfectly.
refuses "an even number of etcd members" "strictly worse than an odd count" \
  "${base_pg[@]}" --set etcd.replicaCount=2

refuses "a DCS disruption budget that permits the quorum" "nobody can renew" \
  "${base_pg[@]}" --set etcd.podDisruptionBudget.maxUnavailable=2

refuses "a router budget that permits every router" "nothing can reach" \
  "${base_pg[@]}" --set router.podDisruptionBudget.maxUnavailable=2

refuses "two router listeners on one port" "cannot bind the same port" \
  "${base_pg[@]}" --set router.standbyPort=5432

refuses "a database with no router at all" "no path around it" \
  "${base_pg[@]}" --set router.replicaCount=0

refuses "an unpinned DCS image" "etcd.image.digest is empty" \
  "${base_pg[@]}" --set etcd.image.digest= --set etcd.image.tag=

refuses "an unpinned router image" "router.image.digest is empty" \
  "${base_pg[@]}" --set router.image.digest= --set router.image.tag=

refuses "an unpinned bootstrap image" "etcd.bootstrapImage.digest is empty" \
  "${base_pg[@]}" --set etcd.bootstrapImage.digest= --set etcd.bootstrapImage.tag=

refuses "replacing the one-per-node rule by accident" "the one that applies" \
  "${base_pg[@]}" --set 'affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].weight=1'

# Every `${…}` in the attested config is filled by something the pod is given, and
# nothing excluded from the snapshot is dead weight. This is the failure mode the
# hostname split introduced: a renamed variable is not a bad render, it is a
# config loader that throws before the first listener — the whole deployment is a
# crash loop and no golden diff would have mentioned it.
note "every placeholder in the attested config has something that fills it"
for case in api-one-model api-campaign api-billing-stripe api-no-models api-external-only api-endpoint-hostname api-external-endpoints; do
  if output=$(python3 charts/tests/config_placeholders.py confidential-router-api "charts/tests/cases/$case.yaml"); then
    printf '%s\n' "$output" | sed "s/\$/ ($case)/"
  else
    printf '%s\n' "$output"
    fail "charts/tests/config_placeholders.py $case"
  fi
done

# The listing/chart seam again — the one confidential-s3's check above asks — on
# the listing that needed it most and never had it asked. `consumer_fields.py`
# existed from confidential-s3 0.1.1 and was only ever run
# against that listing, while `confidential-router` passed the deployer's address
# into two chart values — one sealed, one a literal in the container's env list.
# Four published versions later a measurement found it: two deployments identical
# but for who clicked deploy, two digests, and a personal address inside both
# signed snapshots (SUP-241).
#
# Once per case rather than once, and that is the shape of the hole: a chart
# renders an env var only on the path that uses it, so a single set of values
# clears the paths it happens to exercise and says nothing about the rest. The
# deployer's address is rendered only alongside a first-sign-in token — on
# `api-one-model` it is neither published nor probed, and `consumer_fields.py`
# says so rather than passing.
note "no attested object of the router carries a consumer value as a literal"
for case in api-bootstrap-token api-campaign api-one-model; do
  if output=$(python3 charts/tests/consumer_fields.py confidential-router \
      "confidential-router-api=charts/tests/cases/$case.yaml"); then
    printf '%s\n' "$output" | sed "s/\$/ ($case)/"
  else
    printf '%s\n' "$output"
    fail "charts/tests/consumer_fields.py confidential-router $case"
  fi
done

# The property this listing exists to have (SUP-211): two deployments of this
# version, under two hostnames in two namespaces, differ only in fields the chart
# excludes and the definition declares. Field by field rather than line by line,
# which is what catches a key that is absent on one side and a pointer that has
# gone stale — see the module docstring.
note "two deployments of the router differ only where the chart says they do"
drift_case() {
  if output=$(python3 charts/tests/evidence_drift.py "$1" "charts/tests/cases/$2.yaml" confidential-router \
      'apiHostname=api.{t}.example' 'consoleHostname=console.{t}.example' "${@:3}"); then
    printf '%s\n' "$output" | sed "s/\$/ ($1, $2)/"
  else
    printf '%s\n' "$output"
    fail "charts/tests/evidence_drift.py $1 $2"
  fi
}
drift_case confidential-router-api api-one-model
drift_case confidential-router-api api-campaign 'invites.landingHostname=landing.{t}.example'
# The second container is in the snapshot too, and nothing about it may follow
# the hostname: the endpoints it verifies are registered at run time, so the
# egress a deployment attests is the same for everybody (ADR-008 §2).
drift_case confidential-router-api api-external-endpoints
drift_case confidential-router-ui ui-default

# Where a deployment's mail goes is a property of its Secret and of nothing it
# attests (SUP-269): no mail, SMTP under two different hosts and senders, and
# Resend all have to render byte-identical attested objects, or two deployments
# of one version that differ only in their mail setup publish two digests. And
# the SMTP password and the Resend key are in the Secret and nowhere else.
note "mail configuration moves nothing a deployment attests"
for case in api-external-only api-one-model api-bootstrap-token; do
  if output=$(python3 charts/tests/mail_invariance.py "charts/tests/cases/$case.yaml"); then
    printf '%s\n' "$output" | sed "s/\$/ ($case)/"
  else
    printf '%s\n' "$output"
    fail "charts/tests/mail_invariance.py $case"
  fi
done

# And the same question with the *consumer* varying, not just the hostname they
# typed. The marketplace fills both of these from the account clicking deploy, so
# two people deploying one version render two different values for them — which is
# a difference no listing may declare, because declaring it admits one deployer.
# On the bootstrap case rather than api-one-model: that is the path where the
# address reaches a container's environment at all, and before SUP-241 it reached
# it as a literal, on the server and on the migration container both.
note "two people deploying the same version of the router attest the same snapshot"
drift_case confidential-router-api api-bootstrap-token \
  'auth.bootstrapEmail=deployer-{t}@example.test' 'auth.adminEmails[0]=deployer-{t}@example.test'

# ---------------------------------------------------------------------------
# swarm-model-server. Every one of these is a deployment that renders cleanly
# and then serves something it should not, or nothing at all.
# ---------------------------------------------------------------------------
base_ms=(helm template ms charts/swarm-model-server --namespace model-server --values charts/tests/cases/model-server-llama.yaml)

# The one that matters most: a public hostname in front of a GPU with no
# credential is the deployment handed to whoever finds the name.
refuses "an inference endpoint published with no key" "does not publish an unauthenticated" \
  "${base_ms[@]}" --set apiKey= --set existingSecret=

refuses "an ingress with no hostname" "hostname is empty" \
  "${base_ms[@]}" --set hostname=

# The weights pin. Without it the deployment serves whatever the network
# returned, and the evidence says nothing about which bytes those were.
refuses "a weights manifest with no files" "will not serve weights it cannot verify" \
  "${base_ms[@]}" --set 'model.weights.files=null'

refuses "a branch name where a commit belongs" "not a 40-character commit sha" \
  "${base_ms[@]}" --set model.weights.revision=main

refuses "a weight file with no sha256" "an unverifiable file is the whole problem" \
  "${base_ms[@]}" --set 'model.weights.files[0].sha256='

refuses "a totalBytes that does not match the files" "edited by hand" \
  "${base_ms[@]}" --set model.weights.totalBytes=1234

# Fails after the download rather than before it, with the volume full.
refuses "a volume too small for the weights" "the download would fail with the volume full" \
  "${base_ms[@]}" --set persistence.size=2Gi

# An engine started with a parser it does not register exits at startup; an
# engine started with the *wrong* parser turns every tool call into prose.
refuses "a tool-call parser the engine does not register" "is not one of the parsers vLLM" \
  "${base_ms[@]}" --set model.toolCalling.parser=llama3-json

# The published engine image is a CUDA build. Without a card the pod starts,
# finds no device, and restarts for ever.
refuses "a GPU-less deployment of a CUDA-only engine" "does not serve on a CPU" \
  "${base_ms[@]}" --set gpu.enabled=false

refuses "an unpinned engine image" "pinned by digest" \
  "${base_ms[@]}" --set image.digest= --set image.tag=

# A model id travels in the connection link's fragment and in an OpenAI request
# body; a space in it breaks both.
refuses "a model id that would break the connection link" "limited to letters, digits" \
  "${base_ms[@]}" --set 'model.id=my model'

refuses "a model with no id at all" "model.id is empty" \
  "${base_ms[@]}" --set model.id=

refuses "TLS switched on with no certificate" "ingress.tls.secretName is empty" \
  "${base_ms[@]}" --set ingress.tls.enabled=true

# SUP-230: a chat template inlined in a listing renders here and is refused by the
# marketplace's publish parse, a long way from whoever wrote it. The chart refuses
# it where the message can say what to do instead.
refuses "a chat template passed inline instead of by file name" "model.chatTemplate is gone" \
  "${base_ms[@]}" --set 'model.chatTemplate=hello {{ bos_token }}'

refuses "a chat template file the chart does not carry" "does not exist" \
  "${base_ms[@]}" --set model.chatTemplateFile=not-here.jinja

# Published paths are composed with each engine's prefix, so a path outside /v1
# would publish /metrics under every engine rather than under one.
refuses "an ingress path outside /v1" "publishes paths under /v1 only" \
  "${base_ms[@]}" --set 'ingress.paths[0]=/metrics'

# ---------------------------------------------------------------------------
# Several engines on one card (SUP-332). Each of these renders a deployment that
# starts, passes a probe for one model and is broken for the other — or does not
# start at all, after the 12 GiB download it needed to find out.
# ---------------------------------------------------------------------------
shared_ms=(helm template ms charts/swarm-model-server --namespace model-server --values charts/tests/cases/model-server-two-engines.yaml)

# The two shapes are exclusive. Setting both renders the single-model shape and
# silently drops the second engine, which is a listing nobody would debug.
refuses "both value shapes at once" "never by both" \
  "${shared_ms[@]}" --set model.id=also-this-one

# The budget. Two engines whose fractions reach 1.0 is the second one failing to
# start after loading its weights, with "free memory" in the message and a card
# that looks half empty to anyone who checks with nvidia-smi.
refuses "fractions of one card that add up to all of it" "share one 1.0" \
  "${shared_ms[@]}" --set engines[0].model.gpuMemoryUtilization=0.7

refuses "an engine with no share of the card named" "a share nobody chose" \
  "${shared_ms[@]}" --set engines[1].model.gpuMemoryUtilization=null

refuses "an engine with no context length named" "take the model's own maximum" \
  "${shared_ms[@]}" --set engines[1].model.maxModelLen=null

# The name is a URL path segment, a port name and a directory, so each of these
# breaks something different and all of them render.
refuses "an engine with no name" "identified by name" \
  "${shared_ms[@]}" --set engines[1].name=

refuses "an engine name that is not a port name" "container port name" \
  "${shared_ms[@]}" --set engines[1].name=Gemma_2

refuses "an engine named after one of the engine's own routes" "the engine's own routes" \
  "${shared_ms[@]}" --set engines[1].name=metrics

refuses "two engines with one name" "has to be unique" \
  "${shared_ms[@]}" --set engines[1].name=llama

refuses "two engines on one port" "would fail to bind" \
  "${shared_ms[@]}" --set engines[1].port=8000

refuses "two engines serving one model id" "unaddressable" \
  "${shared_ms[@]}" --set engines[1].model.id=llama-3.2-3b-instruct

# Tensor parallelism and a shared card are different answers to the same
# question, and asking for both gives each engine every device.
refuses "several engines across several cards" "one model from several" \
  "${shared_ms[@]}" --set gpu.count=2

# The volume holds every engine's weights, not the largest one's.
refuses "a volume sized for one of two models" "the download would fail with the volume full" \
  "${shared_ms[@]}" --set persistence.size=8Gi

# The three things a published endpoint must not expose, asserted on the render
# rather than trusted to the values file.
note "swarm-model-server publishes only what authenticates"
for case in model-server-llama model-server-gemma model-server-qwen-fp8 model-server-qwen-next-fp8 model-server-two-engines; do
  rendered=$(helm template ms charts/swarm-model-server --namespace model-server \
    --values "charts/tests/cases/$case.yaml" 2>&1) || { fail "$case (render)"; continue; }
  problems=""
  # Every ingress path ends at /v1: vLLM authenticates /v1 and leaves /metrics,
  # /docs and /tokenize open — under an engine's prefix as much as without one.
  # One leading segment is allowed because that is an engine's own --root-path;
  # that the prefix belongs to the engine behind the path, and reaches its port,
  # is engine_routing.py below.
  paths=$(printf '%s\n' "$rendered" | awk '/^kind: Ingress$/,0' | grep -oE '^\s+- path: .*' | sed 's/.*path: //; s/"//g')
  for path in $paths; do
    case "$path" in /v1*) ;; /*/v1*) ;; *) problems="$problems published-path:$path" ;; esac
  done
  [ -n "$paths" ] || problems="$problems no-ingress-paths"
  # The key is referenced, never written into an argument or a literal env value.
  printf '%s\n' "$rendered" | grep -q 'secretKeyRef' || problems="$problems key-not-by-reference"
  # A list item, not a mention: the chart's own comment explains why the flag is
  # not used, and a bare substring match would flag that comment.
  printf '%s\n' "$rendered" | grep -qE '^\s+- "?--api-key' && problems="$problems key-on-the-command-line"
  # The same flag in the JSON command lines of engines.json, which are arguments
  # in a ConfigMap rather than in `args` but are published just as plainly.
  printf '%s\n' "$rendered" | grep -qE '"--api-key' && problems="$problems key-in-engines-json"
  # Every container that is not the engine asks for zero GPUs explicitly: a GPU
  # space's LimitRange defaults a missing nvidia.com/gpu to the reserved count.
  printf '%s\n' "$rendered" | grep -q 'nvidia.com/gpu: "0"' || problems="$problems fetcher-wants-a-gpu"
  # The hostname is excluded from the evidence snapshot, or the digest is a
  # property of the deployment rather than of the version.
  printf '%s\n' "$rendered" | grep -q 'swarm.io/exclude-evidence-fields' || problems="$problems hostname-not-excluded"
  if [ -z "$problems" ]; then pass "$case"; else fail "$case:$problems"; fi
done

# The same check for the model-serving family. The release name is fixed per
# listing (`releasePrefix = shortName(listing.name)` on the marketplace side), so
# it is held constant here and only the things a deployment really chooses — the
# namespace, the hostname and the generated key — are varied.
note "two deployments of a model listing differ only in the hostname"
for case in model-server-llama model-server-gemma model-server-qwen-fp8 model-server-qwen-next-fp8 model-server-two-engines; do
  render_ms() {
    helm template ms-fixed charts/swarm-model-server --namespace "$2" \
      --values "charts/tests/cases/$case.yaml" \
      --set "hostname=$1.conf-apps.example" \
      --set "apiKey=$3" 2>&1 | grep -v '^  namespace:'
  }
  a=$(render_ms alpha space-a KEYAAAAAAAAAAAAAAAAAAAAAAAAAAAAA)
  b=$(render_ms beta space-b KEYBBBBBBBBBBBBBBBBBBBBBBBBBBBBB)
  # The key is in a Secret, whose contents the platform lifts out before the
  # snapshot is taken, so a difference there is not one this has to declare.
  declared='alpha.conf-apps.example|beta.conf-apps.example|KEYAAAAAAAAAAAAAAAAAAAAAAAAAAAAA|KEYBBBBBBBBBBBBBBBBBBBBBBBBBBBBB'
  undeclared=$(diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | grep -E '^[<>]' | grep -vE "$declared" || true)
  if [ -z "$undeclared" ]; then
    pass "$case"
  else
    fail "$case: a field differs between two consumers and is not excluded:"
    printf '%s\n' "$undeclared" | sed 's/^/        /'
  fi
done

# The exclusion has to be declared in both places: the annotation is what the
# cloud acts on, and `evidence.exclude` in the listing is what the marketplace
# reads to show it beside the digest.
note "each model listing declares the exclusion its chart annotates"
# Each listing against its own golden. Feeding one golden to all of them would
# still check every listing's declaration, but would only ever resolve the
# llama render's pointer — and a pointer is an index, so the whole point of
# resolving it is that it is checked against the object it indexes.
for pair in "llama-3-2-3b-instruct:model-server-llama" \
            "gemma-2-2b-it:model-server-gemma" \
            "qwen3-coder-30b-a3b-instruct-fp8:model-server-qwen-fp8" \
            "qwen3-coder-next-fp8:model-server-qwen-next-fp8" \
            "whisper-large-v3-turbo:speech-whisper-turbo"; do
  app="${pair%%:*}"
  case_name="${pair##*:}"
  if output=$(python3 - "apps/$app/app.yaml" "charts/tests/golden/$case_name.yaml" <<'PYTHON'
import sys, yaml
definition = yaml.safe_load(open(sys.argv[1]))
golden = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d]
ingress = next(d for d in golden if d["kind"] == "Ingress")
annotated = ingress["metadata"]["annotations"]["swarm.io/exclude-evidence-fields"]
pointers = [p.strip() for p in annotated.split(",") if p.strip()]

# Every pointer has to resolve, and to resolve to the hostname it claims to
# name. They are indexes, so a second rule added above would leave a
# well-formed exclusion pointing at the wrong value and nothing else here
# would notice.
host = ingress["spec"]["rules"][0]["host"]
for pointer in pointers:
    node = ingress
    for token in pointer.strip("/").split("/"):
        node = node[int(token)] if isinstance(node, list) else node[token]
    if node != host:
        sys.exit(f"{pointer} resolves to {node!r}, not the ingress host {host!r}")

# Every place the hostname appears in this object has to be one of them.
def host_pointers(node, prefix=""):
    if isinstance(node, dict):
        for key, value in node.items():
            yield from host_pointers(value, f"{prefix}/{key}")
    elif isinstance(node, list):
        for index, value in enumerate(node):
            yield from host_pointers(value, f"{prefix}/{index}")
    elif node == host:
        yield prefix

found = set(host_pointers(ingress["spec"], "/spec"))
missing = found - set(pointers)
if missing:
    sys.exit(f"the hostname also appears at {sorted(missing)}, which is not excluded")

declared = definition.get("evidence", {}).get("exclude", [])
fields = {f for entry in declared for f in entry.get("fields", [])}
for pointer in pointers:
    if pointer not in fields:
        sys.exit(f"the listing does not declare {pointer}: {sorted(fields)}")
names = {entry["match"].get("name") for entry in declared}
if ingress["metadata"]["name"] not in names:
    sys.exit(f"the listing's exclusion matches {names}, not {ingress['metadata']['name']}")
print(f"{len(pointers)} pointer(s), all resolved and declared")
PYTHON
  ); then
    pass "$app ($output)"
  else
    fail "$app: $output"
  fi
done

# ---------------------------------------------------------------------------
# The component shape (SUP-839). The same chart with no public name of its own,
# for a listing that composes an OpenAI-compatible endpoint behind its own front
# end — and with the model named by preset, because "which model" is a question
# put to a person and the answer has to reach the chart as one value.
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# The extraction component (SUP-874). Documents are the sensitive asset in a RAG
# listing, so what this checks is the half a reviewer cannot see by reading
# values: that no model can be fetched at request time, that there is no
# hostname in any object, and that the key never leaves a Secret.
# ---------------------------------------------------------------------------
note "the extraction component keeps its guarantees in the render"
if output=$(python3 charts/tests/doc_ingest.py 2>&1); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/doc_ingest.py"
fi

note "the vetted model presets are what they claim to be"
if output=$(python3 charts/tests/model_presets.py 2>&1); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/model_presets.py"
fi

# Published nothing, authenticated anyway. A cluster-internal endpoint is behind
# no gateway, so the key is the only thing between it and whatever else lands in
# the namespace — and the licence of the weights has to be in the evidence, which
# is the artefact a tenant can read what they agreed to out of.
note "the component shape publishes no hostname and still authenticates"
for case in model-server-component model-server-component-two-presets; do
  rendered=$(helm template ms charts/swarm-model-server --namespace model-server \
    --values "charts/tests/cases/$case.yaml" 2>&1) || { fail "$case (render)"; continue; }
  problems=""
  printf '%s\n' "$rendered" | grep -q '^kind: Ingress' && problems="$problems published-an-ingress"
  # No hostname in any object, which is what makes this shape's digest a
  # property of the version rather than of the deployment.
  printf '%s\n' "$rendered" | grep -qE '^\s+host:' && problems="$problems a-hostname-in-an-object"
  printf '%s\n' "$rendered" | grep -q 'ClusterIP' || problems="$problems not-a-cluster-service"
  printf '%s\n' "$rendered" | grep -q 'VLLM_API_KEY' || problems="$problems no-key-demanded"
  printf '%s\n' "$rendered" | grep -q 'secretKeyRef' || problems="$problems key-not-by-reference"
  printf '%s\n' "$rendered" | grep -qE '^\s+- "?--api-key' && problems="$problems key-on-the-command-line"
  printf '%s\n' "$rendered" | grep -qE '"--api-key' && problems="$problems key-in-engines-json"
  printf '%s\n' "$rendered" | grep -q 'nvidia.com/gpu: "0"' || problems="$problems fetcher-wants-a-gpu"
  printf '%s\n' "$rendered" | grep -q 'commercialSelfHosting' || problems="$problems licence-not-attested"
  if [ -z "$problems" ]; then pass "$case"; else fail "$case:$problems"; fi
done

# `expectedDigest` is a promise that two deployments of one version attest the
# same snapshot. The published shape earns it by excluding the hostname; this one
# has nothing to exclude, and that is a property worth asserting rather than
# inferring — the namespace is the only thing left that differs, and the platform
# drops it by default.
note "two deployments of the component shape render the same bytes"
for case in model-server-component model-server-component-two-presets; do
  render_component() {
    helm template ms-fixed charts/swarm-model-server --namespace "$1" \
      --values "charts/tests/cases/$case.yaml" --set "apiKey=$2" 2>&1 | grep -v '^  namespace:'
  }
  a=$(render_component space-a KEYAAAAAAAAAAAAAAAAAAAAAAAAAAAAA)
  b=$(render_component space-b KEYBBBBBBBBBBBBBBBBBBBBBBBBBBBBB)
  # The key is in a Secret, whose contents the platform lifts out of the bundle
  # before the snapshot is taken.
  undeclared=$(diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | grep -E '^[<>]' \
    | grep -vE 'KEYAAAAAAAAAAAAAAAAAAAAAAAAAAAAA|KEYBBBBBBBBBBBBBBBBBBBBBBBBBBBBB' || true)
  if [ -z "$undeclared" ]; then
    pass "$case"
  else
    fail "$case: a field differs between two deployments and nothing excludes it:"
    printf '%s\n' "$undeclared" | sed 's/^/        /'
  fi
done

# Determinism in the other direction: the same parameters twice. A golden diff
# proves a render matches a file committed weeks ago, which covers this — but it
# covers it as a side effect, and the acceptance criterion is about this.
note "a second render of identical parameters is byte-identical"
for case in model-server-llama model-server-gemma model-server-qwen-fp8 model-server-qwen-next-fp8 \
            model-server-two-engines model-server-component model-server-component-two-presets; do
  once=$(helm template ms charts/swarm-model-server --namespace model-server \
    --values "charts/tests/cases/$case.yaml" 2>&1)
  twice=$(helm template ms charts/swarm-model-server --namespace model-server \
    --values "charts/tests/cases/$case.yaml" 2>&1)
  if [ "$once" = "$twice" ]; then pass "$case"; else fail "$case: two renders of one input differ"; fi
done

# Each of these is a listing that would deploy a model nobody chose, or attest a
# model other than the one it serves.
note "a preset and a hand-written model block are not mixed"
preset_ms=(helm template ms charts/swarm-model-server --namespace model-server --values charts/tests/cases/model-server-component.yaml)

# The one that makes "constrained to weights whose licence permits commercial
# self-hosting" a property of the chart rather than of a reviewer's attention: an
# answer to "which model" that this chart has no vetted preset for is a render
# error naming the ones it has.
refuses "a model the chart carries no vetted preset for" "is not a model this chart carries" \
  "${preset_ms[@]}" --set model.preset=some-model-we-never-read-the-licence-of

refuses "a preset and a model id beside it" "the preset names the model" \
  "${preset_ms[@]}" --set model.id=something-else

refuses "a preset and a weights manifest beside it" "the preset is the pin" \
  "${preset_ms[@]}" --set model.weights.repo=someone/else

refuses "a preset and a quantisation beside it" "property of the bytes the preset pinned" \
  "${preset_ms[@]}" --set model.quantization=fp8

refuses "a preset and a chat template beside it" "property of the model" \
  "${preset_ms[@]}" --set model.chatTemplateFile=gemma-2.jinja

refuses "a preset and a tool-call parser beside it" "belongs to the model" \
  "${preset_ms[@]}" --set model.toolCalling.enabled=true

# The component shape has no hostname to protect, and still cannot render without
# a key: the engine's `secretKeyRef` is not optional, so a keyless render does not
# produce an unauthenticated endpoint — it produces a pod the kubelet refuses to
# start, which is a worse way to find out.
refuses "a cluster-internal endpoint with no key" "a namespace is not a trust boundary" \
  "${preset_ms[@]}" --set apiKey= --set existingSecret=

refuses "a render that names no model at all" "model.id is empty and no preset is named" \
  helm template ms charts/swarm-model-server --namespace model-server \
  --set apiKey=TESTKEYtestkey0123456789abcdefAB --set ingress.enabled=false

refuses "a preset in both value shapes at once" "never by both" \
  "${preset_ms[@]}" --set 'engines[0].name=llama' \
  --set 'engines[0].model.preset=gemma-2-2b-it' \
  --set 'engines[0].model.maxModelLen=8192' \
  --set 'engines[0].model.gpuMemoryUtilization=0.3'

# The admission criterion itself, tested on a chart copy carrying a preset that
# fails it — there is deliberately no such preset in the repository, and a
# refusal nobody exercises is a refusal that stops working.
note "a preset whose licence does not permit commercial self-hosting is refused"
preset_probe="$(mktemp -d)"
cp -r charts/swarm-model-server "$preset_probe/chart"
python3 - "$preset_probe/chart/files/models" <<'PYTHON'
import pathlib, sys
models = pathlib.Path(sys.argv[1])
text = (models / "llama-3.2-3b-instruct.yaml").read_text()
text = text.replace("id: llama-3.2-3b-instruct", "id: research-only", 1)
text = text.replace("commercialSelfHosting: true", "commercialSelfHosting: false", 1)
(models / "research-only.yaml").write_text(text)
PYTHON
if output=$(helm template ms "$preset_probe/chart" --namespace model-server \
      --values charts/tests/cases/model-server-component.yaml \
      --set model.preset=research-only 2>&1); then
  fail "a research-only preset rendered instead of failing"
elif printf '%s' "$output" | grep -q "not marked as permitting commercial self-hosting"; then
  pass "research-only weights are refused at render time"
else
  fail "a research-only preset failed for the wrong reason"
  printf '%s\n' "$output" | sed 's/^/        /'
fi
rm -rf "$preset_probe"

# TLS is off in every listing because the platform terminates it, but if anyone
# turns it on the hostname appears a second time under /spec/tls/0/hosts/0 — and
# one unexcluded copy is enough to make the digest a property of the deployment.
note "the hostname stays excluded when TLS is switched on"
tls_render="$(mktemp)"
if helm template ms charts/swarm-model-server --namespace model-server \
      --values charts/tests/cases/model-server-llama.yaml \
      --set ingress.tls.enabled=true --set ingress.tls.secretName=tls > "$tls_render" 2>&1 \
   && python3 - "$tls_render" <<'PYTHON'
import sys, yaml
ingress = next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"] == "Ingress")
pointers = {p.strip() for p in
            ingress["metadata"]["annotations"]["swarm.io/exclude-evidence-fields"].split(",")}
host = ingress["spec"]["rules"][0]["host"]
if ingress["spec"]["tls"][0]["hosts"] != [host]:
    sys.exit("the TLS block does not carry the hostname this test assumes")
for expected in ("/spec/rules/0/host", "/spec/tls/0/hosts/0"):
    if expected not in pointers:
        sys.exit(f"{expected} is not excluded: {sorted(pointers)}")
PYTHON
then
  pass "both /spec/rules/0/host and /spec/tls/0/hosts/0 are excluded"
else
  fail "a TLS-enabled render leaves the hostname in the snapshot"
  sed 's/^/        /' "$tls_render"
fi
rm -f "$tls_render"

# Every object in the pod, parsed the way a cluster parses it. The `engines` shape
# renders its ConfigMap from the other branch of the same template, which is
# where a lost `---` glues two objects into one document and leaves a golden diff
# with nothing to say.
note "the model server renders every object of each of its shapes"
inventory_shape swarm-model-server model-server-llama swarm-model-server
inventory_shape swarm-model-server model-server-gemma swarm-model-server:template
inventory_shape swarm-model-server model-server-two-engines swarm-model-server:shared
inventory_shape swarm-model-server model-server-component swarm-model-server:component
inventory_shape swarm-model-server model-server-component-two-presets swarm-model-server:component-shared

# Three agreements between the Ingress, the Service and the engines' own command
# lines, each of which renders perfectly from one side and serves nothing from
# the other (SUP-332).
note "every engine in the pod is published, authenticated and alone on its port"
for case in model-server-llama model-server-gemma model-server-qwen-fp8 model-server-qwen-next-fp8 model-server-two-engines \
            model-server-component model-server-component-two-presets; do
  if output=$(python3 charts/tests/engine_routing.py "$case" 2>&1); then
    printf '%s\n' "$output"
  else
    printf '%s\n' "$output"
    fail "charts/tests/engine_routing.py $case"
  fi
done

# What Kubernetes would do for a second container — notice it died, stop it on a
# delete, keep its logs apart — the supervisor has to do for a second engine,
# because the two of them are one container. None of it is visible to a render.
note "the supervisor and the readiness probe answer for every engine"
if output=$(python3 charts/tests/supervisor_guard.py 2>&1); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/supervisor_guard.py"
fi

# The assumption the whole shared-card routing rests on: an engine behind
# `--root-path /coder` *authenticates* /coder/v1 rather than merely routing it.
# An engine that routed it without guarding it would publish an unauthenticated
# inference endpoint on a public hostname, and the render would look the same.
note "a prefixed path is authenticated, not merely routed"
if output=$(python3 charts/tests/root_path_guard.py 2>&1); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/root_path_guard.py"
fi

# The fetcher is what stands between the manifest and the GPU, so its refusals
# are tested rather than read. It is loaded from the chart's files/ directory —
# the same bytes the ConfigMap carries — and handed manifests it must reject,
# then one it must satisfy: a write that leaves its bytes in the page cache is
# what gets the init container OOMKilled on a limit sized from its resident set.
note "the weights fetcher refuses what the manifest should not be able to say"
if output=$(python3 charts/tests/fetcher_guard.py 2>&1); then
  pass "$(printf '%s' "$output" | tail -1)"
else
  fail "charts/tests/fetcher_guard.py"
  printf '%s\n' "$output" | sed 's/^/        /'
fi

# `.Files.Get` must hand the template over verbatim. If Helm ever rendered it —
# or if someone "fixed" the braces by escaping them — the model would be served a
# template with holes in it, and nothing downstream would say so.
note "the chat template reaches the ConfigMap unrendered"
if output=$(python3 - <<'PYTHON'
import subprocess, sys, yaml, pathlib
rendered = subprocess.run(
    ["helm", "template", "ms", "charts/swarm-model-server", "--namespace", "model-server",
     "--values", "charts/tests/cases/model-server-gemma.yaml"],
    capture_output=True, text=True, check=True).stdout
docs = [d for d in yaml.safe_load_all(rendered) if d]
cm = next((d for d in docs
           if d["kind"] == "ConfigMap" and d["metadata"]["name"].endswith("chat-template")), None)
if cm is None:
    sys.exit("the gemma case rendered no chat-template ConfigMap")
served = cm["data"]["chat-template.jinja"].rstrip("\n")
source = pathlib.Path(
    "charts/swarm-model-server/files/chat-templates/gemma-2.jinja").read_text().rstrip("\n")
if served != source:
    sys.exit("the rendered template differs from the file in the chart")
for needed in ("{{ bos_token }}", "{%- if messages[0]['role'] == 'system' -%}"):
    if needed not in served:
        sys.exit(f"{needed!r} did not survive into the ConfigMap")
# The engine has to be told to use it.
deployment = next(d for d in docs if d["kind"] == "Deployment")
args = deployment["spec"]["template"]["spec"]["containers"][0]["args"]
if "--chat-template" not in args:
    sys.exit("the ConfigMap is rendered but the engine is never pointed at it")
print(f"{len(served)} bytes, byte-identical to the file, and the engine is pointed at it")
PYTHON
); then
  pass "$output"
else
  fail "$output"
fi

note "the connection link matches its specification"
if output=$(python3 charts/tests/smoke/model-server.py --self-test 2>&1); then
  pass "docs/model-connection-link.md test vectors ($(printf '%s' "$output" | grep -c '  ok ') vectors)"
else
  fail "docs/model-connection-link.md test vectors"
  printf '%s\n' "$output" | sed 's/^/        /'
fi

for app in llama-3-2-3b-instruct gemma-2-2b-it qwen3-coder-30b-a3b-instruct-fp8 qwen3-coder-next-fp8 whisper-large-v3-turbo; do
  if output=$(python3 - "apps/$app/app.yaml" <<'PYTHON'
import pathlib, sys, yaml
sys.path.insert(0, "charts/tests/smoke")
# The checker is a script, not a module; load it by path so the parser under test
# is literally the one the smoke run uses.
import importlib.util
spec = importlib.util.spec_from_file_location("ms", "charts/tests/smoke/model-server.py")
ms = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ms)

definition = yaml.safe_load(open(sys.argv[1]))
outputs = {o["id"]: o for o in definition["outputs"]}
link_output = outputs.get("connectionLink")
if not link_output:
    sys.exit("the listing emits no connectionLink output")
if link_output.get("type") != "secret":
    sys.exit(f"connectionLink is type {link_output.get('type')!r}, not 'secret': a link is a "
             f"credential with a URL around it")

# What the marketplace will substitute: a hostname and a generated key of the
# shape the platform's generator emits (A-Za-z0-9, >= 32).
key = "GENERATEDkey0123456789abcdefABCD"
link = (link_output["value"]
        .replace("{{ params.apiHostname }}", "m.conf-apps.example")
        .replace("{{ params.apiKey }}", key))
if "{{" in link:
    sys.exit(f"an expression was left unsubstituted: {link}")

base, model, parsed_key = ms.parse_connection_link(link)
if parsed_key != key:
    sys.exit(f"the key round-tripped as {parsed_key!r}")
declared = definition["components"][0]["deployment"]["values"]["base"]["model"]["id"]
if model != declared:
    sys.exit(f"the link says model={model!r} but the chart serves {declared!r}")
if base != "https://m.conf-apps.example/v1":
    sys.exit(f"unexpected base URL {base!r}")

# The key parameter has to constrain its alphabet, because an output template has
# no percent-encoder: punctuation in a key would split the link on its own
# separators.
params = {p["id"]: p for p in definition["parameters"]}
pattern = params["apiKey"].get("validation", {}).get("pattern")
if pattern != "^[A-Za-z0-9]+$":
    sys.exit(f"apiKey's pattern is {pattern!r}; the link needs a URL-safe alphabet")
print(f"model={model} key={len(parsed_key)} chars")
PYTHON
  ); then
    pass "$app emits a parseable link ($output)"
  else
    fail "$app: $output"
  fi
done

# ---------------------------------------------------------------------------
# Whisper large-v3-turbo on CPU (SUP-1127). A second engine, and a second chart,
# because `swarm-model-server` cannot be configured into this one: it is
# `runtimeClassName: nvidia` with `nvidia.com/gpu: 1` by contract and it runs
# `vllm serve`, and vLLM's Whisper path is CUDA-only. What this listing claims
# that no other one here does is that there is no card involved at all, which is
# the first thing checked below.
# ---------------------------------------------------------------------------
note "the speech server renders every object it is supposed to"
inventory_shape swarm-speech-server speech-whisper-turbo swarm-speech-server

note "swarm-speech-server pins its image by a real digest"
if output=$(python3 charts/tests/digests.py swarm-speech-server); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/digests.py swarm-speech-server"
fi

# Five properties of the render that a golden diff restates rather than asserts:
# no GPU anywhere, the three weight paths agreeing, the probes meaning what the
# chart says they mean, the key staying in its Secret, and the two published
# routes going to the Service that exists. The file says why each one is here.
note "the speech server keeps its guarantees in the render"
if output=$(python3 charts/tests/speech_server.py 2>&1); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/speech_server.py"
fi

note "every image the speech listing renders is declared by its listing"
if output=$(python3 charts/tests/declared_images.py whisper-large-v3-turbo engine \
      swarm-speech-server charts/tests/cases/speech-whisper-turbo.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/declared_images.py whisper-large-v3-turbo"
fi

note "the heaviest pod the speech listing renders is within its declared maxPod"
if output=$(python3 charts/tests/max_pod.py whisper-large-v3-turbo \
      engine:swarm-speech-server:speech-whisper-turbo); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/max_pod.py whisper-large-v3-turbo"
fi

note "two consumers of the speech listing attest the same snapshot"
if output=$(python3 charts/tests/evidence_drift.py swarm-speech-server \
      charts/tests/cases/speech-whisper-turbo.yaml whisper-large-v3-turbo \
      'hostname={t}.conf-apps.superprotocol.dev' \
      'apiKey=KEY{t}0123456789abcdefABCDEFGHIJKL'); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py swarm-speech-server"
fi

# Each of these deploys cleanly and then does not work, or works while claiming
# something untrue about itself.
note "the speech server refuses what would deploy cleanly and not work"
speech_ss=(helm template ss charts/swarm-speech-server --namespace speech-server
           --values charts/tests/cases/speech-whisper-turbo.yaml)

# The one that is not an error anywhere else in the stack: CTranslate2 falls back
# to float32 on a device that cannot execute the type it was given, so a float16
# compute type is a deployment three times slower than its operator believes and
# nothing says so.
refuses "a compute type a CPU cannot execute" "not a type CTranslate2 can execute on a CPU" \
  "${speech_ss[@]}" --set model.computeType=float16

refuses "a thread pool larger than the container's CPU limit" "does not transcribe faster" \
  "${speech_ss[@]}" --set model.cpuThreads=8

refuses "less than one whole core" "less than one whole core" \
  "${speech_ss[@]}" --set resources.cpu=500m

# The engine discovers which repository on its volume is a servable speech model
# by reading the model card. Without it the pod starts, `/v1/models` answers with
# an empty list and every transcription is a 404 — and the only thing wrong is a
# file somebody pruned from the manifest for looking like documentation.
nocard="$(mktemp)"
python3 - charts/tests/cases/speech-whisper-turbo.yaml "$nocard" <<'PYTHON'
import sys, yaml
values = yaml.safe_load(open(sys.argv[1]))
weights = values["model"]["weights"]
card = next(entry for entry in weights["files"] if entry["path"] == "README.md")
weights["files"] = [entry for entry in weights["files"] if entry["path"] != "README.md"]
weights["totalBytes"] -= card["size"]
yaml.safe_dump(values, open(sys.argv[2], "w"))
PYTHON
refuses "a manifest with no model card in it" "the engine only \*finds\* it at all" \
  helm template ss charts/swarm-speech-server --namespace speech-server --values "$nocard"
rm -f "$nocard"

refuses "a volume that cannot hold the weights" "the download would fail with the volume full" \
  "${speech_ss[@]}" --set persistence.size=1Gi

# The same arithmetic for the other volume shape, where being over the size is
# worse: an emptyDir past its `sizeLimit` does not fail the write, the kubelet
# evicts the pod — a restart loop rather than an error message.
refuses "an emptyDir that cannot hold the weights" "would have the pod evicted" \
  "${speech_ss[@]}" --set persistence.enabled=false --set persistence.size=1Gi

refuses "a published endpoint with no key" "would hand the deployment's CPU" \
  "${speech_ss[@]}" --set apiKey= --set existingSecret=

refuses "a hostname-less published endpoint" "there is no name to serve on" \
  "${speech_ss[@]}" --set hostname=

refuses "publishing a route outside /v1" "this chart publishes the two routes the listing claims" \
  "${speech_ss[@]}" --set 'ingress.paths[0]=/health'

refuses "a branch name where a commit sha belongs" "not a 40-character commit sha" \
  "${speech_ss[@]}" --set-string model.weights.revision=main

# TLS is off in every listing because the platform terminates it, but if anyone
# turns it on the hostname appears a second time under /spec/tls/0/hosts/0.
note "the speech server's hostname stays excluded when TLS is switched on"
speech_tls="$(mktemp)"
if helm template ss charts/swarm-speech-server --namespace speech-server \
      --values charts/tests/cases/speech-whisper-turbo.yaml \
      --set ingress.tls.enabled=true --set ingress.tls.secretName=tls > "$speech_tls" 2>&1 \
   && python3 - "$speech_tls" <<'PYTHON'
import sys, yaml
ingress = next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"] == "Ingress")
pointers = {p.strip() for p in
            ingress["metadata"]["annotations"]["swarm.io/exclude-evidence-fields"].split(",")}
host = ingress["spec"]["rules"][0]["host"]
if ingress["spec"]["tls"][0]["hosts"] != [host]:
    sys.exit("the TLS block does not carry the hostname this test assumes")
for expected in ("/spec/rules/0/host", "/spec/tls/0/hosts/0"):
    if expected not in pointers:
        sys.exit(f"{expected} is not excluded: {sorted(pointers)}")
PYTHON
then
  pass "both /spec/rules/0/host and /spec/tls/0/hosts/0 are excluded"
else
  fail "a TLS-enabled render leaves the hostname in the snapshot"
  sed 's/^/        /' "$speech_tls"
fi
rm -f "$speech_tls"

# The fetcher is the same file as swarm-model-server's, copied rather than shared
# because a chart published to an append-only repository carries its own bytes.
# Copied is not the same as current, and a divergence here is a weights fetcher
# whose guarantees were fixed once in one place.
note "the speech server's weights fetcher is the one that was tested"
if diff -u charts/swarm-model-server/files/fetch-weights.py \
          charts/swarm-speech-server/files/fetch-weights.py > /tmp/speech-fetcher-diff.$$ 2>&1; then
  pass "byte-identical to charts/swarm-model-server/files/fetch-weights.py"
else
  fail "the two copies of fetch-weights.py have diverged"
  sed 's/^/        /' /tmp/speech-fetcher-diff.$$
fi
rm -f /tmp/speech-fetcher-diff.$$

# ---------------------------------------------------------------------------
# Confidential RAG (SUP-840), ported from NVIDIA's open RAG reference
# architecture. Five components and three charts of this repository's own, so
# every check that can be asked of the composed render is asked here.
# ---------------------------------------------------------------------------

note "every image the Confidential RAG listing renders is declared by its listing"
rag_images() {
  if output=$(python3 charts/tests/declared_images.py confidential-rag "$1" "$2" "charts/tests/cases/$3.yaml"); then
    printf '%s\n' "$output"
  else
    printf '%s\n' "$output"
    fail "charts/tests/declared_images.py confidential-rag $1"
  fi
}
rag_images inference  swarm-model-server      model-server-component
rag_images embeddings text-embeddings-server  rag-embeddings
rag_images reranker   text-embeddings-server  rag-reranker
rag_images vectors    milvus-standalone       rag-vectors
rag_images ingest     swarm-doc-ingest        doc-ingest-component
rag_images rag        confidential-rag        rag-stack

# The worst option the model and embedder parameters allow, because that is what
# `resources.min` and `resources.maxPod` are declared for. Rendering only the
# default would leave the large embedder's 6Gi unweighed — and the preset does
# not apply the engine's sizing, the listing carries it, so a listing that
# forgot to would put a 30B engine in a 12Gi container.
note "the heaviest pod the Confidential RAG listing renders is within its declared maxPod"
if output=$(python3 charts/tests/max_pod.py confidential-rag \
      embeddings:text-embeddings-server:rag-embeddings-arctic \
      reranker:text-embeddings-server:rag-reranker \
      vectors:milvus-standalone:rag-vectors \
      ingest:swarm-doc-ingest:doc-ingest-component \
      rag:confidential-rag:rag-stack); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/max_pod.py confidential-rag"
fi

note "the Confidential RAG charts default every image to a digest"
for chart in text-embeddings-server milvus-standalone confidential-rag; do
  if output=$(python3 charts/tests/digests.py "$chart"); then
    printf '%s\n' "$output"
  else
    printf '%s\n' "$output"
    fail "charts/tests/digests.py $chart"
  fi
done

note "every object of the Confidential RAG render is its own document"
rag_inventory() {
  if output=$(python3 charts/tests/inventory.py "$1" "charts/tests/cases/$2.yaml" ${3:+"$3"}); then
    printf '%s\n' "$output"
  else
    printf '%s\n' "$output"
    fail "charts/tests/inventory.py $1 $2"
  fi
}
rag_inventory text-embeddings-server rag-embeddings
rag_inventory text-embeddings-server rag-reranker text-embeddings-server:rerank
rag_inventory milvus-standalone      rag-vectors
rag_inventory confidential-rag       rag-stack
rag_inventory confidential-rag       rag-stack-unbound
rag_inventory confidential-rag       rag-stack-no-uploads

# The property the listing's `expectedDigest` rests on. The pipeline chart has
# exactly one field that differs between two consumers — the Ingress host — and
# the two component charts have none at all, because neither renders an Ingress.
note "two consumers of Confidential RAG attest the same snapshot"
if output=$(python3 charts/tests/evidence_drift.py confidential-rag \
      charts/tests/cases/rag-stack.yaml confidential-rag \
      'hostname={t}.conf-apps.superprotocol.dev' \
      'console.password=ACCESS-{t}' \
      'console.sessionKey=SESSION-SIGNING-KEY-FOR-{t}-0123456789'); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py confidential-rag"
fi
if output=$(python3 charts/tests/evidence_drift.py text-embeddings-server \
      charts/tests/cases/rag-embeddings.yaml confidential-rag \
      'apiKey=KEY-FOR-{t}-0123456789abcdef'); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py text-embeddings-server"
fi
if output=$(python3 charts/tests/evidence_drift.py milvus-standalone \
      charts/tests/cases/rag-vectors.yaml confidential-rag \
      'auth.rootPassword=VECTOR-PASSWORD-FOR-{t}-012345'); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py milvus-standalone"
fi
# The sixth component, composed in 0.1.8. It renders no Ingress at all, so the
# only thing varying between two consumers is its generated key — which is in a
# Secret and therefore outside the snapshot. Asked anyway: a key that ever
# reached an env value or an argument would make this listing's declared digest a
# property of the deployment.
if output=$(python3 charts/tests/evidence_drift.py swarm-doc-ingest \
      charts/tests/cases/doc-ingest-component.yaml confidential-rag \
      'apiKey=INGEST-KEY-FOR-{t}-0123456789abcd'); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py swarm-doc-ingest"
fi

note "attaching a document corpus changes only the Secret"
if output=$(python3 charts/tests/rag_binding.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/rag_binding.py"
fi

note "the retriever asks for no more than the reranker will accept"
if output=$(python3 charts/tests/rag_reranker_budget.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/rag_reranker_budget.py"
fi

note "the console is the only door, and only its probe is outside the session"
if output=$(python3 charts/tests/rag_console.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/rag_console.py"
fi

# The instrument, not the fix. 0.1.6 and 0.1.7 each corrected a reason the
# reranker was doing nothing, and each was found by deploying and reading a
# citation — because the fallback was silent. What 0.1.8 adds is the reporting,
# and reporting is code in a ConfigMap rather than a value in a render, so it is
# exercised rather than diffed. Same file for what an uploaded document becomes,
# because "charts are cited as images" is a promise in the listing's copy and a
# branch in that code.
note "a degraded reranker and a submitted document are reported as what they are"
if output=$(python3 charts/tests/rag_instruments.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/rag_instruments.py"
fi

# Each of these renders cleanly and then loses a tenant's data or publishes an
# open door, so the chart refuses it while there is still a human looking.
note "Confidential RAG refuses the configurations that fail in the cluster"
base_rag=(helm template rag charts/confidential-rag --namespace confidential-rag --skip-tests
          --values charts/tests/cases/rag-stack.yaml)

# The one that would be found by a tenant losing documents. The gated corpus is
# dropped and rewritten whenever it moves; one collection for both would delete
# every submitted file on the next refresh, with nothing in any log or panel
# saying it had happened.
refuses "one collection for the gated corpus and the uploads" "would delete every uploaded document" \
  "${base_rag[@]}" --set server.uploadCollection=documents

refuses "an extraction service with no key" "a namespace is not a trust boundary" \
  "${base_rag[@]}" --set ingest.apiKey=

refuses "an extraction service with no address" "ingest.url is required" \
  "${base_rag[@]}" --set ingest.url=

refuses "a retriever asking for more than the reranker accepts" "maximum allowed batch size" \
  "${base_rag[@]}" --set server.topK=40 --set server.ef=100

refuses "a console with no password" "the console is the whole of what stands in front" \
  "${base_rag[@]}" --set console.password=

refuses "an ingress with no class" "served by nothing" \
  "${base_rag[@]}" --set ingress.className=

# ---------------------------------------------------------------------------
# Confidential Vulnerability Analysis (SUP-843), ported from NVIDIA's open
# vulnerability-analysis reference architecture. Two components; the listing's
# own chart renders one pod with three containers, an attested agent
# configuration and an attested egress allowlist, and each of those is asked for
# directly below rather than left to a golden diff.
# ---------------------------------------------------------------------------

note "every image the Confidential Vulnerability Analysis listing renders is declared by its listing"
cva_images() {
  if output=$(python3 charts/tests/declared_images.py confidential-vulnerability-analysis "$1" "$2" "charts/tests/cases/$3.yaml"); then
    printf '%s\n' "$output"
  else
    printf '%s\n' "$output"
    fail "charts/tests/declared_images.py confidential-vulnerability-analysis $1"
  fi
}
cva_images inference swarm-model-server                   vuln-analysis-engine
cva_images analysis  confidential-vulnerability-analysis  vuln-analysis-stack

note "the heaviest pod the Confidential Vulnerability Analysis listing renders is within its declared maxPod"
if output=$(python3 charts/tests/max_pod.py confidential-vulnerability-analysis \
      inference:swarm-model-server:vuln-analysis-engine \
      analysis:confidential-vulnerability-analysis:vuln-analysis-stack); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/max_pod.py confidential-vulnerability-analysis"
fi

note "the Confidential Vulnerability Analysis chart defaults every image to a digest"
if output=$(python3 charts/tests/digests.py confidential-vulnerability-analysis); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/digests.py confidential-vulnerability-analysis"
fi

note "every object of the Confidential Vulnerability Analysis render is its own document"
if output=$(python3 charts/tests/inventory.py confidential-vulnerability-analysis charts/tests/cases/vuln-analysis-stack.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/inventory.py confidential-vulnerability-analysis"
fi

# The property the listing's `expectedDigest` rests on. This chart has exactly
# one field that differs between two consumers — the Ingress host — and the
# engine component has none at all, because it renders no Ingress.
note "two consumers of Confidential Vulnerability Analysis attest the same snapshot"
if output=$(python3 charts/tests/evidence_drift.py confidential-vulnerability-analysis \
      charts/tests/cases/vuln-analysis-stack.yaml confidential-vulnerability-analysis \
      'hostname={t}.conf-apps.superprotocol.dev' \
      'console.password=ACCESS-{t}' \
      'console.sessionKey=SESSION-SIGNING-KEY-FOR-{t}-0123456789'); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py confidential-vulnerability-analysis"
fi

note "the attested agent configuration carries no web tool, and names the engine beside it"
if output=$(python3 charts/tests/cva_config.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/cva_config.py"
fi

note "the egress guard admits one host, and the pipeline's clients go through it"
if output=$(python3 charts/tests/cva_egress.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/cva_egress.py"
fi

note "the console is the only door, and the analysis API is on loopback behind it"
if output=$(python3 charts/tests/cva_console.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/cva_console.py"
fi


# ---------------------------------------------------------------------------
# Confidential Clinical Documentation (SUP-873), ported from NVIDIA's open
# ambient-provider reference architecture. Two components; the listing's own
# chart renders one pod with three containers, an attested door and an egress
# allowlist with nothing in it.
#
# The diarization floors are this listing's subject rather than a tuning knob: a
# transcript with no speaker separation still produces a fluent, correctly
# structured note that attributes the patient's symptoms to the clinician, and
# nothing in a render says so. What the floors are, that they reach the
# container, and that none of them is zero, are asked directly below.
# ---------------------------------------------------------------------------

note "every image the clinical-documentation listing renders is declared by its listing"
if output=$(python3 charts/tests/declared_images.py confidential-clinical-documentation \
      scribe confidential-clinical-documentation charts/tests/cases/clinical-doc-stack.yaml \
      inference swarm-model-server charts/tests/cases/clinical-doc-engine.yaml); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/declared_images.py confidential-clinical-documentation"
fi

note "the heaviest pod the clinical-documentation listing renders is within its declared maxPod"
if output=$(python3 charts/tests/max_pod.py confidential-clinical-documentation \
      scribe:confidential-clinical-documentation:clinical-doc-stack \
      inference:swarm-model-server:clinical-doc-engine); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/max_pod.py confidential-clinical-documentation"
fi

note "two consumers of the clinical-documentation listing attest the same snapshot"
if output=$(python3 charts/tests/evidence_drift.py confidential-clinical-documentation \
      charts/tests/cases/clinical-doc-stack.yaml confidential-clinical-documentation \
      'hostname={t}.conf-apps.superprotocol.dev' \
      'console.password=ACCESS-{t}' \
      'console.sessionKey=SESSION-SIGNING-KEY-FOR-THE-GOLDEN-{t}' \
      'inference.apiKey=INFERENCE-{t}'); then
  # The three generated credentials ARE varied here, unlike the single-cell and
  # transaction-model cases: they are in a Secret, whose values the snapshot drops, and
  # varying them is what proves none of them leaked into an attested object on the way.
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/evidence_drift.py confidential-clinical-documentation"
fi

# What attaching a transcript corpus does to THIS CHART's render: nothing outside the Secret,
# whose values the platform lifts out before the snapshot is taken.
#
# Note carefully what this does NOT say, because the first version of this listing said it and
# it was wrong: it does not mean a gated deployment and an ungated one attest the same digest.
# The MARKETPLACE adds the gatekeeper egress sidecar's own objects to a gated deployment — a
# ConfigMap, a Deployment, a Service and the Secret holding its client certificate — and the
# cloud digests those too (nine resources ungated, thirteen gated, measured on real
# deployments). The listing declares the gated number; `apps/tests/gated_digest.py` is what
# refuses an ungated one. This check is about the chart alone, and it is still worth having:
# if a patch ever put a connection into an env value, a ConfigMap or an argument, the binding
# would reach an attested object and no two gated deployments would agree either.
note "attaching a transcript corpus changes nothing in this chart outside the Secret"
if diff -u <(strip_secret charts/tests/golden/clinical-doc-stack.yaml) \
            <(strip_secret charts/tests/golden/clinical-doc-stack-bound.yaml) >/tmp/ccd-bind-diff.$$ 2>&1; then
  pass "bound and unbound renders differ in the Secret alone"
else
  fail "bound and unbound renders differ outside the Secret"
  sed 's/^/        /' /tmp/ccd-bind-diff.$$
fi
rm -f /tmp/ccd-bind-diff.$$

# The card, the door, the floors and the one env value that would make every note fail while
# every probe stayed green. None of them is visible in a golden diff. See the file.
note "the clinical-documentation chart's claims are true of its own manifests"
if output=$(python3 charts/tests/clinical_doc.py); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "charts/tests/clinical_doc.py"
fi

# Each of these is a configuration that renders cleanly and then fails in the cluster, or works
# while being something other than what the listing says it is.
base_ccd=(helm template ccd charts/confidential-clinical-documentation --namespace clinical-doc --values charts/tests/cases/clinical-doc-stack.yaml)

refuses "a console with no password" "the console is the whole of what stands in front" \
  "${base_ccd[@]}" --set console.password=

refuses "a session key short enough to guess" "shorter than 32 characters" \
  "${base_ccd[@]}" --set console.sessionKey=short

refuses "a scribe bound to the pod address" "must be 127.0.0.1" \
  "${base_ccd[@]}" --set scribe.listenAddress=0.0.0.0

refuses "an ingress with no class" "served by nothing" \
  "${base_ccd[@]}" --set ingress.className=

refuses "a generation endpoint with no model name" "inference.model is required" \
  "${base_ccd[@]}" --set inference.model=

refuses "a generation URL the OpenAI client cannot use" "must end in /v1" \
  "${base_ccd[@]}" --set inference.url=http://swarm-model-server:8000

# The one that matters most, and the only check in this file whose failure mode is a deployment
# that works: a floor of zero passes every diarization result, including one that put both
# people in one cluster.
refuses "a diarization floor of zero" "a floor of zero means every diarization result passes" \
  "${base_ccd[@]}" --set scribe.diarization.floors.segmentPurity=0

refuses "a diarization floor above one" "is a fraction and cannot exceed 1.0" \
  "${base_ccd[@]}" --set scribe.diarization.floors.assignedWordFraction=1.5

refuses "a speaker COUNT where a distance threshold belongs" "not a speaker count" \
  "${base_ccd[@]}" --set scribe.diarization.threshold=2

# A Pod that asks for the one card stays Pending for ever beside a generation engine that then
# cannot start either, and the cloud reports `ready: 0` with no reason.
refuses "a GPU request on the pod that is not the engine" "gives the one card to exactly one container" \
  "${base_ccd[@]}" --set 'scribe.resources.limits.nvidia\.com/gpu=1'

# An allowlist with an entry in it is a claim this listing does not make.
refuses "an egress allowlist with a host in it" "this deployment reaches nothing" \
  "${base_ccd[@]}" --set egress.allowHost=api.example.com

refuses "a guard on the pod address, which is an egress path for the whole space" "must be 127.0.0.1" \
  "${base_ccd[@]}" --set egress.listenAddress=0.0.0.0

# An ingress-side 413 is an error the deployment never sees and a clinician cannot act on.
refuses "an ingress body limit below the upload the scribe accepts" "the error a clinician reads would come from nginx" \
  "${base_ccd[@]}" --set ingress.maxBodySize=8m

note "Result"
if [ "$failures" -eq 0 ]; then
  printf '  everything passed\n\n'
else
  printf '  %s check(s) failed\n\n' "$failures"
  exit 1
fi
