#!/usr/bin/env bash
#
# The self-test for verify_pins.py: one fixture repository per shape of mistake,
# and a recorded attestation lookup for each, so the gate's own behaviour is
# checked without the network and without waiting on ghcr.io.
#
#   scripts/verify-pins/run.sh          # the fixtures (offline, ~1s)
#   scripts/verify-pins/run.sh --live   # the fixtures, then this working tree against real gh
#
# Why recordings rather than live lookups: three of the four failing shapes cannot
# be produced live at all. Nobody can push an image to ghcr.io/super-protocol that
# has no attestation, or an attestation whose predicate disagrees with its own
# signing certificate — which is exactly why those shapes have never been tested
# and exactly what a provenance gate has to get right. The recordings are the real
# `gh attestation verify --format json` output, trimmed to the fields a verdict
# reads (`verify_pins.py --record` writes them), with the failing cases edited from
# there.
#
# fixtures/main-attestations.json is the recording of the pins on main. Re-record it
# when a listing re-pins, from a tree where the live gate passes:
#
#   scripts/verify-pins/verify_pins.py --record scripts/verify-pins/fixtures/main-attestations.json
#
# and update the digests and the commit in fixtures/*/ to match — good-train is the
# regression that says the 0.18.3 train traces to one commit, and it is only that
# as long as it carries that train's digests.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"

verifier="$here/verify_pins.py"
fixtures="$here/fixtures"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0

# Each case runs the gate against fixtures/<case>/, with the recorded lookups of
# main overlaid by fixtures/<case>/attestations.json when there is one, and asserts
# the exit status and every string a reader would need the output to name.
case_run() {
  local name="$1" expected="$2"
  shift 2

  local attestations="$work/$name.json"
  python3 - "$fixtures/main-attestations.json" "$fixtures/$name/attestations.json" "$attestations" <<'PY'
import json, sys
base = json.load(open(sys.argv[1]))
try:
    base.update(json.load(open(sys.argv[2])))
except FileNotFoundError:
    pass
json.dump(base, open(sys.argv[3], "w"))
PY

  local output="$work/$name.out"
  local status=0
  python3 "$verifier" --root "$fixtures/$name" --attestations "$attestations" \
    --summary "$work/$name.md" >"$output" 2>&1 || status=$?

  if [ "$status" != "$expected" ]; then
    echo "  FAIL  $name: exit $status, expected $expected"
    sed 's/^/        /' "$output"
    failures=$((failures + 1))
    return
  fi

  local missing=0
  for needle in "$@"; do
    if ! grep -qF -- "$needle" "$output"; then
      echo "  FAIL  $name: the output never says \"$needle\""
      missing=1
    fi
  done
  if [ "$missing" != 0 ]; then
    sed 's/^/        /' "$output"
    failures=$((failures + 1))
    return
  fi

  echo "  ok    $name"
}

# The job summary of a case that has already run. case_run reads stdout, and stdout is
# not what anybody reads on a pull request: the Markdown is. Where a verdict exists to
# be reported — the heading a chart pin left to its listing appears under, and the
# listing named beside it — the assertion belongs on the surface that carries it.
summary_says() {
  local name="$1"
  shift

  for needle in "$@"; do
    if ! grep -qF -- "$needle" "$work/$name.md"; then
      echo "  FAIL  $name: the job summary never says \"$needle\""
      failures=$((failures + 1))
      return
    fi
  done
  echo "  ok    $name summary"
}

echo "verify-pins fixtures"

# The train on main. Three first-party pins, one source revision, and the commit
# printed in full — a reviewer reads this instead of re-running anything, so the
# whole commit has to be in the output and not an abbreviation of it.
case_run good-train 0 \
  "82769ff3fc764ab9c6e176280874175a4e5c09b4" \
  "listing confidential-router 0.18.3" \
  "charts/confidential-router-api/values.yaml: image" \
  "charts/confidential-router-api/values.yaml: externalEndpoints.image" \
  "charts/confidential-router-ui/values.yaml: image" \
  "apps/confidential-router/app.yaml: components[router-api].images[0]" \
  "every first-party pin traces to an attested commit"

# A tag where the digest belongs. This is what a chart looks like mid-re-pin: the
# digest emptied, the tag filled in, and every other check in this repository
# still green — the goldens set their own digests and `helm lint` has no opinion.
case_run tag-not-digest 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "digest is empty — what is pinned is the tag main-82769ff"

# The same mistake made by deleting the key rather than emptying it. Nothing
# downstream distinguishes the two, so neither does this.
case_run first-party-tag-only 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "is first-party and declares no digest"

# The pin written as one string. Recognising only mappings made this chart vanish
# from the verdict: exit 0, "every first-party pin traces to an attested commit",
# over a first-party image pinned by tag. The listing beside it still declares the
# right digest, which is the realistic shape — the listing moved, the chart did not.
case_run string-form-pin 1 \
  "charts/confidential-router-ui/values.yaml: image" \
  "is first-party and declares no digest"

# A chart that names no version at all — no digest and no tag — and a listing that
# declares the digest for it. That is not an unpinned image, it is the pin living in the
# listing (ADR-007 item 4): the marketplace rewrites the render to the declared digest,
# which this same run traces to a commit two rows above. The case that matters next to
# `tag-not-digest` and `string-form-pin`: those two also leave the chart's digest empty,
# and they are still failures, because a tag is a version the chart does name.
case_run listing-pinned 0 \
  "charts/confidential-router-api/values.yaml: image" \
  "pinned by apps/confidential-router/app.yaml: components[router-api].images" \
  "every first-party pin traces to an attested commit"

summary_says listing-pinned \
  '### Pinned by the listing' \
  '| `charts/confidential-router-api/values.yaml: image` | `ghcr.io/super-protocol/confidential-router/router-api` | `apps/confidential-router/app.yaml: components[router-api].images` |'

# The same string pin with no tag either, and the listing declaring the right digest —
# which is `listing-pinned` in every respect except the one that matters. A string is
# rendered into the Pod spec as the bytes it is: no template composes the reference, so
# nothing refuses what is missing, and the deployment pulls `:latest`. Leaving a pin to
# the listing is something only the mapping form can do.
case_run string-form-untagged 1 \
  "charts/confidential-router-ui/values.yaml: image" \
  "is first-party and declares no digest"

# Two listings on one chart and only one of them declares the repository — the shape
# `cohort-agent` already has a second listing for (SUP-1251). The condition is every
# listing, not any: the chart renders an image the Lab variant's allow-list does not
# carry, so that deployment has nothing to be rewritten to and the cloud refuses the
# manifest. Accepting it because the other listing declares it would pass a pin that is
# only pinned somewhere else.
case_run listing-pin-undeclared 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "is first-party and declares no digest, and neither does apps/confidential-router-lab/app.yaml: components[router-api].images"

# The same chart with no listing above it at all. publish-charts.yml publishes every
# chart with a Chart.yaml whether a listing references it or not, and it is installable
# from the chart repository on its own — so "the listing declares it" is not a reading
# available here, and the pin is simply missing.
case_run chart-no-listing 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "no listing installs chart confidential-router-api to declare one"

# A decoy resolved dependency ahead of the git one, with the commit behind it
# forged. Reading resolvedDependencies[0] finds no gitCommit there, skips the
# comparison and passes — an advertised guarantee turned off by the order of an
# array the attested workflow writes.
case_run decoy-dependency 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "the signing certificate attests commit 82769ff3fc764ab9c6e176280874175a4e5c09b4" \
  "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

# Nothing in the predicate resolves a commit at all, which is what an upstream
# predicate change looks like from here. Skipping the cross-check would be the
# convenient reading and would leave the guarantee advertised and absent.
case_run no-predicate-commit 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "resolves no source commit"

# A digest nothing attests. The realistic cause is a digest copied from a local
# build or from a registry the release workflow never pushed to; the failure has
# to name the digest, because the next question is always "which one".
case_run no-attestation 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd" \
  "attestation verification failed" \
  "listing confidential-router 0.18.3 — charts/confidential-router-api/values.yaml: image" \
  "the rest of this listing traces to 82769ff3fc764ab9c6e176280874175a4e5c09b4"

# The same registry error over every first-party digest a listing declares, which is
# not the same mistake at all: one pin failing beside an attested train is a re-pin
# that stopped half way, and this is a whole listing version nothing vouches for —
# `cohort-agent` 0.1.6, pinned to images built before SUP-1305 made this repository
# attest its pushes. It kept `main` red for three days and the log named neither the
# version nor the absent train, so the two shapes read identically (SUP-1396).
case_run version-unattested 1 \
  "listing cohort-agent 0.1.6 — apps/cohort-agent/app.yaml: components[cohort-agent].images[0]" \
  "no pin of this listing traces to a commit in Super-Protocol/cohort-agent" \
  "no attestations found in the OCI registry"

# The half-rebased train: the API re-pinned, the console left on the revision
# before it. Both digests are real, both attestations verify, and the listing
# deploys two halves of one contract built from two different commits.
case_run split-train 1 \
  "pins from Super-Protocol/confidential-router share no source commit" \
  "82769ff3fc764ab9c6e176280874175a4e5c09b4" \
  "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" \
  "charts/confidential-router-ui/values.yaml: image"

# One digest attested at two commits, which is the same bytes built again from a
# byte-identical context rather than two different images — `cohort-agent`'s
# `.dockerignore` excludes `listing/`, its Images workflow runs on every push to
# `main`, and so the commit that re-pinned the listing rebuilt and re-attested
# `gate` and `node` exactly as they were (SUP-1396). The train is what decides it:
# the sets intersect in the commit the listing was pinned from, so the listing was
# built from one revision and the second attestation is a fact about it rather
# than a contradiction. This used to be four failures on a green listing.
case_run reproduced-rebuild 0 \
  "listing cohort-agent 0.1.8" \
  "a262f388fb3b72e8aabcf12041cd626c34942a16, f9daf045cb4898bbe4e64ba64833a94504da30f0" \
  "every first-party pin traces to an attested commit"

summary_says reproduced-rebuild \
  'Super-Protocol/cohort-agent @ `a262f388fb3b72e8aabcf12041cd626c34942a16`' \
  '| `a262f388fb3b72e8aabcf12041cd626c34942a16, f9daf045cb4898bbe4e64ba64833a94504da30f0` |'

# The commit in the SLSA predicate is set by the workflow being attested; the one
# in the signing certificate comes from the OIDC token and is not the workflow's
# to write. Reading only the predicate would make this pass.
case_run forged-predicate 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "the signing certificate attests commit 82769ff3fc764ab9c6e176280874175a4e5c09b4"

# An attestation whose signing certificate names no source revision. The commit in
# the predicate is there and is right — reading that one and calling it provenance
# is the shortcut this refuses, so the verdict is "could not tell" rather than a
# commit taken from the field the attested workflow writes.
case_run no-source-commit 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "signing certificate names no source commit"

# An attestation that verifies, for a different image than the one pinned, with a
# decoy subject ahead of ours so the match has to be searched for rather than read
# off index 0. `gh` rejects the mismatch itself today; the check stays because the
# bundle a future offline or registry-fetched verification hands back is not
# guaranteed to.
case_run subject-mismatch 1 \
  "charts/confidential-router-api/values.yaml: image" \
  "the pin declares ghcr.io/super-protocol/confidential-router/router-api@sha256:367aab94" \
  "router-api@sha256:dddd"

if [ "${1:-}" = "--live" ]; then
  echo
  echo "verify-pins live, against $root"
  python3 "$verifier" --root "$root" || failures=$((failures + 1))
fi

echo
if [ "$failures" != 0 ]; then
  echo "verify-pins self-test: $failures failure(s)"
  exit 1
fi
echo "verify-pins self-test: every case behaves as it should."
