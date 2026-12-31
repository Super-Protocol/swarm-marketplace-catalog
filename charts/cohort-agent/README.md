# `cohort-agent` chart

One Cohort Agent node: one Pod with `gate`, `node` and `records-mcp` — and
`guardrails` and `dashboard` when a deployment asks for them — one Service, one
Ingress on the chosen hostname, a ConfigMap that carries the hostname and the
Secrets that carry everything organization-specific.

A first cut, landed in SUP-1269 so that the first real node pair could be
deployed on the development cloud before the recording clouds existed. SUP-1251
finishes the listing (`../app.yaml`), the SBOM and the Lab C version on top of
it.

## What a deployment has to supply

| Value | |
|---|---|
| `hostname` | The host this node answers on. Its Deployment Evidence is published there, every handshake proof is bound to it, and it is the node's SPIFFE trust domain. Nothing here guesses it. |
| `organizationPack` | The signed organization pack, as a JSON string. Sensitive. |
| `images.*.digest` | One digest per image. The listing declares them and the marketplace rewrites the spec to them. |
| `imagePullSecret.dockerconfigjson` or `.name` | Optional. The GHCR packages are public and pull anonymously, so a deployment needs no pull secret; these values remain for a private mirror (SUP-1260, ADR-007 item 4). |
| `dashboard.*` | The demo dashboard, off by default. See below. |

## The pack is the whole of the organization

Everything that makes this deployment *this organization* is in one signed
document and therefore in one Secret (ADR-007 item 6): the role, the pinned cloud
roots with their cached collateral, the approved peer digests, this node's own
evidence digest, the dataset pointer, the officer's public key — and, under
`policies`, the files of the policy set the same officer signed:

```json
{
  "version": "1",
  "organization": "clinic",
  "officer": { "kid": "…", "jwk": { … } },
  "trust": { "organization": "clinic", "roots": [ … ],
             "peers": [ { "hostname": "…", "organization": "…", "displayName": "Lab A",
                          "cloud": "…", "cloudBuild": "…" } ],
             "approvedDigests": [ … ],
             "boundary": { "displayName": "Clinic", … } },
  "trustSignature": "…",
  "policies": {
    "boundary.cedar": "…", "entities.json": "…",
    "policy-set.json": "…", "policy-set.sig": "…", "schema.cedarschema": "…"
  }
}
```

The chart writes `pack.json` from those bytes **unaltered** — base64 of the
string it was given, never a re-serialisation — because a pack is the document a
sceptic diffs against what the officer signed. `policies` is read out of it to
fill the second Secret, which the node reads as a directory, and `guardrails` —
where the pack carries one — fills a third, which the `guardrails` container reads
as a directory and the node hashes against the value the officer signed
(ADR-010 §8.2). Three Secrets rather than one because a Secret key may not contain
`/`, so one Secret would mount both directories in one flat path; mounting one
Secret twice needs an `items` list, and a per-organization key list in the Pod
spec is a per-organization digest.

The node refuses to start on a pack whose trust section is unsigned, signed by
another officer or edited after signing, and on a policy set whose files do not
match the manifest the officer approved. There is no degraded mode.

## Why two deployments render the same manifests

ADR-007 item 6: a listing version has one evidence digest per collecting-cloud
API build, so two deployments may differ only in fields that are declared as
excluded. This chart keeps to that in three ways, and `../tests/run.sh` asserts
each of them:

- the hostname reaches the containers through a ConfigMap whose `/data` is
  excluded, so the Pod spec carries no hostname at all;
- the Ingress carries `swarm.io/exclude-evidence-fields` for its `host` (and for
  its TLS host list where TLS is enabled here);
- both Secrets are mounted **whole**, with no `items` list, so the Pod spec names
  the Secrets and never their keys — a per-organization key list in the spec
  would be a per-organization digest.

The test that matters most renders the chart for two organizations, masks the
hostname, drops the Secrets and diffs: the result has to be empty.

## What the first two deployments measured

Two deployments of this chart on `cohort-dev` on 2026-12-27 (SUP-1269), as `clinic` and `lab-a`
with different hostnames, different organization packs, different officer keys and different
policy sets, published **the same** Deployment Evidence digest,
`bba21bbf8ac7c22197082e1a343cafca09eaa3e68992ce5aa310c1014fed02cc`. Replacing both packs and
re-rendering left the marketplace's own `renderDigest` unchanged, which is the Secret placement
witnessed rather than argued.

Two other things that deployment taught, both now asserted by `../tests/run.sh`:

- **Request must equal limit.** A cluster space is created with a LimitRange whose
  `maxLimitRequestRatio` is 1 and whose floor is 100m / 128Mi. A container that asks for less than
  its limit is refused *at admission*: no Pod is created, the ReplicaSet reports `FailedCreate`,
  and what an operator sees is a hostname answering 503. The first render of this chart broke that
  rule.
- **A container that exits is a Pod that restarts forever.** `records-mcp` is inert, not absent;
  it serves `/healthz` on localhost and stays up. `guardrails` does the same where the pack signs
  no rails: it serves `/v1/rails/configs` as an empty list rather than exiting, so one readiness
  probe covers an organization with a model and a laboratory without.

A third is not the chart's to fix: nothing outside the Pod can reach `/internal/*` on a published
cluster space, which is what makes the gate's monopoly real and also means a handshake has to be
started by the node itself (architecture 2.3 and 2.7).

## The rails sidecar

`guardrails.enabled` puts a fourth container in the Pod: NeMo Guardrails, running
the input and output rails the officer signed (ADR-010 §8). It is off by default
for the reason the dashboard is — a container in the Pod changes the Deployment
spec and therefore this listing version's evidence digest, so a deployment that
turns it on is a different measured version and the listing has to say which. The
`0.2.0` listing (SUP-1384) is the one that turns it on.

Its only caller is `node`, over loopback, and its only callee is `node`, over
loopback: `COHORT_NODE_RELAY_URL` is the node's `POST /internal/model/complete`,
which the node answers only while it is waiting on a completion of its own. The
Confidential Router is reached by the node and by nothing else.

A node whose pack signs a rails configuration and whose Pod has no sidecar
**refuses to start**, so the pack's claim and the Pod cannot silently disagree.

## The demo dashboard

`dashboard.enabled` adds a fourth container and a second Ingress host: a
read-only screen of this node's own session, for this organization (SUP-1249,
ADR-009).

**Enabling it changes the evidence digest.** It is a container in the Pod, so the
Deployment spec differs, and a deployment that serves a board is a different
measured version from one that does not. That is why it is off by default and why
the chart tests render it as its own case — the listing has to declare which
version a deployment runs, and "with the dashboard" is one.

| Value | |
|---|---|
| `dashboard.enabled` | Off by default. |
| `dashboard.hostname` | The host the board is served on. Its **own**, never a path under the gate's: everything on the gate's hostname is protocol surface a peer reads before it trusts anything. Required when enabled. **Serve it to the right people.** |
| `dashboard.peerStatusUrls` | The other organizations' public status pages (`https://<peer>/public/status`). The only addresses the dashboard reaches over the network; its own node and gate it reads over loopback. |
| `dashboard.boardOrder` | Hostnames in the order the organizations appear on screen. |

The last two are per-organization, so they go through the public ConfigMap whose
`/data` is excluded from the evidence, exactly as the hostname does. A list of
peers rendered into the Pod spec would make two deployments of one listing version
measure differently (ADR-007 item 6); the chart tests check that it does not.

## The public surface, and the surface that must stay private

The Ingress routes `/` to `gate`, and everything `gate` serves is
unauthenticated on purpose (architecture 2.4):

- `/.well-known/cohort-agent/identity.json` and `/.well-known/agent-card.json` —
  what a caller must be able to read *before* it trusts anything here;
- `/a2a/handshake/hello` and `/a2a/handshake/prove` — what establishes who a
  caller is;
- `/a2a` — refused without the session those hand out.

`/.well-known/swarm-evidence` is the platform's and is answered in front of this.
If a deployment ever puts an auth proxy here, the `/.well-known/` paths and the
handshake have to be excluded from it: on a stand where the identity path answers
with a redirect or a 403, a handshake fails in a way that reads as an attestation
failure.

With the dashboard enabled, its own hostname routes to its own port and serves
one read-only page and the stream behind it. It is on a second host rather than a
path so that nothing about a screen sits in front of the handshake.

`node`, `records-mcp` and `guardrails` bind `127.0.0.1` and have no container
port and no Service. That is what makes "the gate is the only way in" a boundary rather than
a convention — `/internal/identity`, `/internal/exchange`, `/internal/a2a` and
`/internal/handshake/initiate` are reachable from inside the Pod and from nowhere
on the network.

## Rendering it locally

```bash
listing/tests/run.sh          # helm lint, golden renders and the invariants
UPDATE=1 listing/tests/run.sh # after an intended change
```
