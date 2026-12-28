# Cohort Agent

A node that lets one organization's agent work with another's data without either side handing
over the data or the question.

Two deployments of this listing attest each other before anything is answered: each reads the
other's signed Deployment Evidence, checks it is hardware-bound to a confidential environment its
own privacy officer pinned, and compares the code digest against the versions that officer
approved. A peer whose evidence does not match is refused at the gate, by name and by reason,
before a single record is read.

```
inbound   pharma  ADMITTED  boundary.admitted   Permitted by clinic-aggregates.
outbound  lab-a   ADMITTED  boundary.admitted   Permitted by clinic-aggregates.
outbound  lab-c   BLOCKED   attestation.digest
    digest.not-approved: cohort-rec-m-lab-c… attests to abc21bdbf9f4…, which this
    organization has not approved for cloud build api-pin-077ba74c
```

What crosses after a handshake is not records. The overlap between two cohorts is computed as a
private set intersection, so neither side learns the other's identifiers, and what leaves the
boundary is a typed message a Cedar policy admitted, rounded, and suppressed below the minimum
sample size the officer set. Every decision — the attestation, the policy evaluation, the
intersection, the egress — is written as a signed OpenTelemetry receipt, and
`cohort-agent verify` replays the lot against the evidence afterwards on a sceptic's own machine.

## The form is two hostnames and one document

Everything that makes a deployment *this organization* — its role, the clouds it trusts, the
digests it approves, its policy set, its dataset, its study brief and its model endpoint — arrives
as one document signed by its privacy officer, so none of it is a question on the form. The node
refuses to start on a pack signed by somebody else or edited after signing; there is no degraded
mode.

That is not minimalism. A parameter asking for the role, or for the trust roots, would be a second
copy of something the officer already signed, and two copies can disagree — and a role rendered
into the manifests would make every role attest to a different digest, so "the version this
organization approved" would quietly mean "the version in this organization's role".

Three values are fixed in this definition rather than asked, for the same reason:

| | |
|---|---|
| `dashboard.enabled` | The board is a container in the Pod and a second host in the Ingress, so a deployment that serves one renders different manifests from one that does not — two digests for one version. |
| `sessionId` | `s-cohort`, the one key `verify --from <hostnames>` merges several nodes' receipt parts by. It has to be the same string in every deployment that takes part, and the listing version is the only place that can say so. |
| `dashboard.pollIntervalMs` | 250 ms rather than the chart's 1000 ms. The PSI panel's `Running` state lasted 913 ms on the recording clouds, so at the default poll the exchange is a coin flip on camera. |

## `evidence.expectedDigest`

`6aebb6db0e35dc152260b0ec98f84ca3d4bce68ee2e7171796c2527d821ba7b5`, measured on 2026-12-28 under
the prerelease label `0.1.6-rc.1`, which renders exactly what 0.1.6 renders.

It comes from three real deployments — a Pharma on one recording cloud, a Clinic and a Laboratory
on another: three organizations, two clouds, three namespaces, three pairs of hostnames, three
officer keys, three signed packs and three policy sets. The published snapshots are
**byte-identical**: 9 resources, 9,976 bytes, the same number on all three. Then every one of the
three had its whole pack and policy set re-signed and swapped in — `unpublish → reconfigure →
publish`, a full re-render — and the number did not move. That is what `evidence.exclude` claims
for the hostname, witnessed for the whole of the pack.

Read from the cloud (`GET …/deployments/<id>/evidence`), not from the marketplace's pre-apply
render, which is a different number.

The exclusion entries name `cohort-agent-cohort-agent…` rather than `cohort-agent…`: the
marketplace names a component's Helm release `<app name>-<component name>`, so this chart's
`fullname` is the doubled form. The chart's own `swarm.io/exclude-evidence-fields` annotations do
the real work; the block here is what the listing page reads to show the exclusions beside the
digest.

## Where it is authored

`Super-Protocol/cohort-agent`, under `listing/`. This directory and `charts/cohort-agent` are a
mirror of it: `app.yaml` is byte-identical to `listing/app.yaml` at the revision the version was
measured on, and the chart is byte-identical to `listing/chart`. A change starts there, is
re-measured there, and arrives here as a new version — never as an edit to a published one.

That repository also carries the checks a catalog has no reason to know about: that the chart
version the listing pins is the chart in its tree, that the image allow-list is exactly what the
chart renders, that `evidence.exclude` names exactly the pointers the chart annotates, and that
two organizations' renders are identical outside the Secrets.
