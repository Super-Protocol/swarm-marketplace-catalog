#!/usr/bin/env bash
#
# Validates every AppDefinition in apps/ against the marketplace specification's
# JSON Schemas, with ajv.
#
#   apps/tests/run.sh                                    # fetch the pinned spec, validate
#   SPEC_DIR=../swarm-marketplace-spec apps/tests/run.sh  # validate against a checkout
#   SPEC_REF=<sha-or-branch> apps/tests/run.sh            # against another revision
#
# The schemas are not vendored here. A copy in this repository is a second
# contract that drifts from the first one silently, and the drift is exactly what
# this check exists to catch — so the revision is pinned below and moved
# deliberately.
#
# Schema validity is not the whole contract, so two more checks run after it:
#
#   paths.py     a patch has something to patch, and a base key reaches a value
#                the chart actually declares.
#   versions.py  a definition whose content changed also changed its version —
#                otherwise the change never reaches a marketplace that already
#                seeded that version, silently (SUP-108). It compares against
#                BASE_REF, or origin/main when that is unset.
#   gated_digest.py  a definition that declares a data slot declares an
#                `evidence.expectedDigest`, because the marketplace admits a
#                deployment to the gatekeeper only when its version has one
#                (SUP-711) — and, when the slot accepts an interface the gate
#                can serve, says in the evidence block that the number was
#                measured GATED, because an ungated one is a number no gated
#                deployment can produce (SUP-900).
#   digest_render.py  a definition that keeps (or newly declares) an
#                `evidence.expectedDigest` renders exactly what the baseline
#                rendered. The number is measured on a predecessor, so a chart
#                bump, an image re-pin or a moved parameter default underneath it
#                publishes a digest no deployment of that version produces
#                (SUP-996, SUP-1144). Compares against BASE_REF, or origin/main.
#
# Only apps/ is covered. datasets/ and interfaces/ have schemas of their own and
# no check yet; adding them is the same shape of work.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

# swarm-marketplace-spec, the revision these listings are written against:
# `generatedFormat`, the alphabet a generated secret is drawn from, for a
# consumer that will not accept any random string (SUP-830), on top of
# `resources.maxPod`, the heaviest single pod an application schedules, declared
# separately from the quota in `resources.min` (SUP-824), mandatory `gpu.types`
# when `gpu.required` is true (exact nvidia-smi Product Names), the `evidence`
# block, `widget: hostname` (SUP-104), and `type: array` +
# `widget: multiselect` (SUP-98).
#
# A revision pinned here is only half the contract: the marketplace that renders
# a listing validates it against ITS OWN vendored copy of these schemas, and
# `parameter` is `additionalProperties: false`. A definition using a field newer
# than the deployed marketplace is refused on upload, so moving this pin forward
# is also a statement about which `swarm-marketplace-api` build can seed the
# catalog — `generatedFormat` needs one built from swarm-cloud `e7d222b7` or
# later (`build61`).
SPEC_REF="${SPEC_REF:-cb3f68be98ec8a13b1be94723891f8b522522f62}"
SPEC_REPO="${SPEC_REPO:-Super-Protocol/swarm-marketplace-spec}"

# Listings that predate strict validation and do not pass it (SUP-99). They are
# recorded rather than fixed here: whoever republishes one owns its migration,
# and a definition that starts passing has to be taken off this list — which is
# how the debt gets paid rather than forgotten.
#
# The list is EMPTY, and the check above fails a definition that is on it and
# validates, so it stays empty by itself.
#
# confluent-platform and ollama-webui were here for `widget: hostname`, which the
# specification did not define. It defines it as of the revision pinned above
# (SUP-104), and both now validate — so they came off the list rather than stay
# on it as debt nobody owes.
#
# conversational-analyst was here for its top-level `evidence` block. Two things
# were wrong with that entry by the time 4.0.0 re-authored the listing (SUP-709):
# the pinned specification does describe `evidence`, and what the definition
# actually failed on was a patch path with a hyphen in it
# (`oauth2-proxy.config.clientSecret` — the path pattern is
# `^[a-zA-Z_][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)*$`). The chart aliases that subchart
# without the hyphen, so the definition validates whole and the entry is gone.
# Worth knowing the next time something "needs" to go on this list: check what
# ajv actually says rather than what the comment says it said.
KNOWN_INVALID=()

failures=0
note() { printf '\n\033[1m%s\033[0m\n' "$*"; }
pass() { printf '  ok    %s\n' "$*"; }
fail() { printf '  FAIL  %s\n' "$*"; failures=$((failures + 1)); }

is_known_invalid() {
  local candidate="$1" entry
  for entry in "${KNOWN_INVALID[@]}"; do
    [ "$entry" = "$candidate" ] && return 0
  done
  return 1
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

note "Specification schemas"
if [ -n "${SPEC_DIR:-}" ]; then
  schemas="$(cd "$SPEC_DIR/specs" && pwd)"
  pass "from $SPEC_DIR"
else
  curl -sfL --retry 3 --max-time 60 \
    "https://codeload.github.com/${SPEC_REPO}/tar.gz/${SPEC_REF}" \
    | tar -xz -C "$work"
  schemas="$(echo "$work"/swarm-marketplace-spec-*/specs)"
  pass "$SPEC_REPO @ ${SPEC_REF:0:7}"
fi

note "ajv"
npm install --silent --no-save --no-audit --no-fund \
  --prefix "$work" ajv-cli@5.0.0 ajv-formats@2.1.1
ajv="$work/node_modules/.bin/ajv"
pass "$("$ajv" --version 2>/dev/null || echo installed)"

# Every schema except the root is registered by $id, which is what the relative
# $refs inside them resolve to.
refs=()
for schema in "$schemas"/*.schema.json; do
  [ "$(basename "$schema")" = "app-definition.schema.json" ] && continue
  refs+=(-r "$schema")
done

note "apps/*/app.yaml"
for definition in apps/*/app.yaml; do
  [ -f "$definition" ] || continue
  if output=$("$ajv" validate --spec=draft7 --errors=text -c ajv-formats \
      -s "$schemas/app-definition.schema.json" "${refs[@]}" -d "$definition" 2>&1); then
    if is_known_invalid "$definition"; then
      fail "$definition now validates — remove it from KNOWN_INVALID in $0"
    else
      pass "$definition"
    fi
  elif is_known_invalid "$definition"; then
    pass "$definition (known-invalid, SUP-99)"
  else
    fail "$definition"
    printf '%s\n' "$output" | sed 's/^/        /'
  fi
done

note "patch targets and base keys"
if output=$(python3 "$here/paths.py"); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "apps/tests/paths.py"
fi

note "version bumps"
if output=$(python3 "$here/versions.py"); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "apps/tests/versions.py"
fi

# A digest of all zeros is a placeholder somebody left in, not a pin. The schema
# cannot tell the difference — it is a well-formed sha256 reference — and a
# listing that carries one renders, validates, publishes, and then fails to pull
# a single image on the first deployment. Cheaper to say so here.
note "every declared image digest is a real one"
placeholder='sha256:0000000000000000000000000000000000000000000000000000000000000000'
for definition in apps/*/app.yaml; do
  if grep -qF "$placeholder" "$definition"; then
    fail "$definition still declares a placeholder digest"
    grep -nB1 -F "$placeholder" "$definition" | sed 's/^/        /'
  else
    pass "$definition"
  fi
done

# The schema pass above says the shape is right. It cannot say that the strings
# are parseable, because a `{{ … }}` the marketplace will choke on sits inside a
# perfectly valid string — which is how three listings went green here and were
# then refused by the stand's publish parse (SUP-230).
note "every {{ … }} is an expression the marketplace can parse"
for definition in apps/*/app.yaml; do
  [ -f "$definition" ] || continue
  if output=$(python3 "$here/expressions.py" "$definition"); then
    pass "$definition"
  else
    fail "$definition"
    printf '%s\n' "$output" | grep -v '^  FAIL' | sed 's/^/      /'
  fi
done

# A digest is not documentation: the marketplace admits a deployment to the
# gatekeeper only when its version declares one, so a listing with a data slot
# and no digest produces deployments that can never read a gated dataset — and
# nothing in the render, the schema or the deployment says so. Three versions of
# conversational-analyst shipped that way (SUP-711).
#
# Declaring one is not enough either. A deployment that mounts gated data gains
# the egress sidecar's objects and the cloud digests them, so a number measured
# with nothing attached is one no gated deployment can reproduce — and the gate
# compares the declared number against exactly those deployments. Two notebook
# listings shipped that way (SUP-900), so the check also reads the
# `# evidence-configuration:` line the evidence block has to carry.
# Both of that check's exemption lists are empty, which is the point of them and
# also means every run over apps/ exercises only the passing path. The branch
# that empties a list — a listed definition that would otherwise pass fails,
# naming the entry to delete — is reachable on fixtures only, which is how it
# came to be claimed in a comment and absent from the code (SUP-913).
note "the gated-digest rules themselves"
if output=$(python3 "$here/gated_digest.py" --self-test); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "apps/tests/gated_digest.py --self-test"
fi

note "a listing that mounts gated data declares a gated digest"
if output=$(python3 "$here/gated_digest.py"); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "apps/tests/gated_digest.py"
fi

# A declared digest is a measurement of a render, and the render it measured is the
# BASELINE's — nothing can measure a version that has never been deployed. So a
# definition that carries a digest over a chart bump, an image re-pin or a moved
# parameter default is publishing a number no deployment of it can produce, and the
# gate it was meant to pass refuses every one of them. Neither the schema (the digest
# is well-formed), nor versions.py (the version did move), nor the render tests (the
# render is correct) can see it — only the pair of revisions can.
note "the kept-digest rule itself"
if output=$(python3 "$here/digest_render.py" --self-test); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "apps/tests/digest_render.py --self-test"
fi

note "a kept digest means an unchanged render"
if output=$(python3 "$here/digest_render.py"); then
  printf '%s\n' "$output"
else
  printf '%s\n' "$output"
  fail "apps/tests/digest_render.py"
fi

note "Result"
if [ "$failures" -eq 0 ]; then
  printf '  everything passed\n\n'
else
  printf '  %s check(s) failed\n\n' "$failures"
  exit 1
fi
