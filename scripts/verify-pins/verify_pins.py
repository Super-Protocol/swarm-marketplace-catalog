#!/usr/bin/env python3
"""
Every first-party image this catalog pins is traced from its digest to the source
revision an attestation says built it.

A listing version reaches production by being merged to `main`: publish-charts.yml
packages the charts, and a deployment pulls the images those charts pin by digest.
Until this existed, the provenance of those digests was a sentence in a pull
request body — checked by a human reading it, and checked by nothing at all when
nobody read it. Listing 0.18.3 merged and deployed with no recorded review
(SUP-313, #66); its three digests happened to be right, which is luck rather than
a gate.

The direction matters and is the whole point: digest → attestation → commit, never
tag → digest. A scheduled release workflow can re-push the same `main-<sha>` tag
onto a freshly built image (SUP-316), so a tag no longer identifies one image and
resolving one proves nothing. A digest names bytes, and an attestation is the only
statement about where those bytes came from that the workflow which produced them
cannot forge.

What is checked, per pin:

  1. The pin is a real `sha256:` digest, not a tag and not the all-zero
     placeholder. A first-party image declaring no digest at all fails too — our
     own images are digest-pinned or they are not pinned. The one exception is a
     chart that names no version at all, neither digest nor tag, and whose every
     installing listing declares the digest of that repository: that pin is
     `listing-pinned` rather than unpinned, and it is traced where it is written
     down.
  2. `gh attestation verify oci://<registry>/<repository>@<digest>` against the
     source repository derived from the image path exits 0, and the attestation's
     subject is the declared digest under the declared name. The signed bundle is
     fetched from the registry first and from the GitHub API second — see
     TRANSPORTS, where the private-source-repository problem is written down.
  3. Every first-party pin a listing bundles could have come from one source
     revision: the pins' attested commit sets, per source repository, intersect. A
     train is one source revision; a half-rebased re-pin — one chart moved, its
     sibling left behind — is the realistic mistake, and it renders, lints and
     deploys. Sets rather than one commit each, because a digest can honestly
     carry several (4).
  4. The attestation names a revision at all. Several attestations naming several
     revisions of the one repository do not fail: the same bytes built again from
     a byte-identical context are attested again under the later commit, and both
     statements are true of them. Every commit is carried into the verdict and
     printed, so what a reviewer reads is "built at any of these", and 3 is what
     decides whether the bundle has a revision in common.

Third-party images are reported, not attested: nothing in Super-Protocol signs
`ollama/ollama`. They appear in the table marked as such, so the verdict says
plainly which images the gate vouches for and which it only saw.

The commit and the signer workflow are read from the signing certificate
(`sourceRepositoryDigest`, `buildConfigURI`), which GitHub populates from the OIDC
token. The same commit also appears in the SLSA predicate, which the attested
workflow can set — so both are read and a disagreement is a failure rather than a
preference.

    scripts/verify-pins/verify_pins.py                       # this working tree, live gh
    scripts/verify-pins/verify_pins.py --root <dir>          # another tree (fixtures)
    scripts/verify-pins/verify_pins.py --attestations <file> # replay, no network
    scripts/verify-pins/verify_pins.py --record <file>       # record a replay file

Exit status is 0 when every pin is accounted for and 1 otherwise; every failure
line names the listing or chart **and its version**, the file, the key path, the
digest, and what the rest of that bundle traced to, because "verify-pins failed"
on its own sends the reader back to re-running it by hand. The version and the
train are the two the reader could not get from the line before: `main` was red
for three days over `cohort-agent`'s four digests and the log said only that the
registry had no attestation for them, where the fact that settles it is that the
version pinned there was 0.1.6 and that *nothing* in it traced to a commit — the
signature of a listing pinned to images built before its repository attested
anything, rather than of one stale pin (SUP-1396).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

import yaml

DIGEST = re.compile(r"^sha256:[0-9a-f]{64}$")
PLACEHOLDER_DIGEST = "sha256:" + "0" * 64

# What makes an image ours. The source repository is derived from the path rather
# than from a table: `ghcr.io/super-protocol/<repo>/<image>` is built by
# `Super-Protocol/<repo>`, which is how every first-party image in this catalog is
# published. A table would be one more thing to forget to extend when a chart
# gains an image.
FIRST_PARTY_REGISTRY = "ghcr.io"
FIRST_PARTY_OWNER = "super-protocol"
FIRST_PARTY_SOURCE_OWNER = "Super-Protocol"

DEFAULT_REGISTRY = "docker.io"

# How a `listing-pinned` verdict says where the pin actually is. One phrase, used by the
# console line and taken back off for the summary's own column, so the two cannot drift.
PINNED_BY = "pinned by "

# Where to look for the signed bundle, in order. The registry first, because the
# attestations of a **private** source repository are not readable through the
# GitHub API by this repository's workflow token — confidential-s3 was private when
# this job first ran, and its three digests came back HTTP 404 on that run while the
# public router's verified fine. The bundle in the registry needs no such access,
# and trusting it no more: it is verified against the same Sigstore certificate
# identity and the same subject digest, so the registry is transport and not an
# authority. A withheld or swapped bundle is a verification failure, never a pass.
#
# The API stays as the fallback, for an image whose release workflow does not push
# its bundle to the registry (`actions/attest-build-provenance` only does with
# `push-to-registry: true`).
TRANSPORTS = (
    ("registry", ["--bundle-from-oci"]),
    ("GitHub API", []),
)


@dataclass(frozen=True)
class Reference:
    """An image by registry, repository and digest — the only three things a pull needs."""

    registry: str
    repository: str
    digest: str

    def __str__(self) -> str:
        return f"{self.registry}/{self.repository}@{self.digest}"

    @property
    def name(self) -> str:
        return f"{self.registry}/{self.repository}"

    @property
    def first_party(self) -> bool:
        segments = self.repository.split("/")
        return self.registry == FIRST_PARTY_REGISTRY and segments[0] == FIRST_PARTY_OWNER and len(segments) >= 2

    @property
    def source_repository(self) -> str:
        return f"{FIRST_PARTY_SOURCE_OWNER}/{self.repository.split('/')[1]}"


@dataclass
class Pin:
    """Where a digest is written down, so a failure can name it."""

    origin: str  # the file
    key: str  # the key path inside it
    registry: str
    repository: str
    digest: str  # "" when the pin declares none
    tag: str
    declares_digest: bool
    # Whether the template composes the reference out of `repository` and a `digest` or
    # `tag` beside it, rather than reading one written-out string. Only a composed pin can
    # leave its version to the listing: an absent digest is then a hole the template sees
    # and can refuse, where a string renders into the Pod spec verbatim and pulls `:latest`.
    composed: bool = False
    # Which chart this was read from, or which listing component declared it — the
    # `listing-pinned` verdict is a question about one chart and the allow-lists of
    # the components installing it, and recovering either by re-parsing `origin` and
    # `key` is reading a sentence to get a fact back out of it. Exactly one is set.
    chart: str = ""
    component: str = ""

    @property
    def where(self) -> str:
        return f"{self.origin}: {self.key}"

    @property
    def name(self) -> str:
        return f"{self.registry}/{self.repository}"

    @property
    def reference(self) -> Reference | None:
        return Reference(self.registry, self.repository, self.digest) if DIGEST.match(self.digest) else None


@dataclass
class Attestation:
    """The fields a provenance verdict is made of, normalised out of `gh --format json`.

    Both arrays are read whole rather than at index 0. An attestation may name several
    subjects and several resolved dependencies, and the order is the producing
    workflow's to choose: reading `[0]` makes a check that one decoy entry ahead of the
    real one turns off, which for the predicate comparison means an advertised guarantee
    disabled with no signal at all.
    """

    subjects: list[tuple[str, str]]  # (name, digest) of every subject
    commit: str  # certificate sourceRepositoryDigest — from the OIDC token
    predicate_commits: list[str]  # every gitCommit in the predicate — the workflow's own claim
    workflow: str  # certificate buildConfigURI, which carries the ref as well


@dataclass
class Bundle:
    """A listing and the pins it deploys, or a chart nothing bundles yet."""

    name: str
    kind: str  # "listing" or "chart"
    # `metadata.version` of the listing, or `version` of the chart. Carried because a
    # failure line naming only `listing cohort-agent` says nothing a reader can act on:
    # the catalog holds one version of each listing at a time, so the question a red
    # `main` opens is always "which version is pinned here, and is it the one upstream
    # measured" — and answering it meant opening the file (SUP-1396). Empty when the
    # document declares none; a fixture tree need not.
    version: str = ""
    pins: list[Pin] = field(default_factory=list)

    @property
    def where(self) -> str:
        return f"{self.kind} {self.name} {self.version}".rstrip()


@dataclass(frozen=True)
class Installer:
    """A listing component that installs a chart, and the repositories its allow-list pins.

    A component is the unit rather than a listing, because the allow-list is: the render
    path refuses a manifest naming an image that is not in *that component's* `images:`
    (marketplace specification §2.7), so a digest declared under a sibling component is
    not one this chart's render can be rewritten to.
    """

    listing: str
    component: str
    declared: frozenset[str]  # the image names this component declares a digest for

    @property
    def where(self) -> str:
        return f"apps/{self.listing}/app.yaml: components[{self.component}].images"


@dataclass
class Catalog:
    """What the repository declares: the bundles to verify, and who installs each chart.

    The index is here because `listing-pinned` is not a question one bundle can answer. A
    chart that leaves its first-party digest to its listing is pinned only while *every*
    component installing it declares that repository — including the ones in other
    listings, which the bundle being verified knows nothing about.
    """

    bundles: list[Bundle] = field(default_factory=list)
    installers: dict[str, list[Installer]] = field(default_factory=dict)


# --------------------------------------------------------------------------- #
# Reading the pins out of the repository
# --------------------------------------------------------------------------- #


def split_reference(name: str) -> tuple[str, str]:
    """`ghcr.io/super-protocol/x` → ("ghcr.io", "super-protocol/x"); `ollama/ollama` → the default registry.

    A listing names an image as one string and may or may not carry the registry;
    a chart splits the two. Both have to normalise to the same reference or the
    same image counts twice.
    """
    head, _, rest = name.partition("/")
    if rest and ("." in head or ":" in head or head == "localhost"):
        return head, rest
    return DEFAULT_REGISTRY, name


def parse_image_string(value: str) -> dict:
    """`ghcr.io/super-protocol/x/y:main-abc@sha256:…` → the same four fields a block spells out.

    The order is forced: the digest comes off at the last `@`, then the tag at the
    last `:` *after* the last `/` — so `localhost:5000/x` keeps its registry port
    and `python:3.12-slim` does not keep its tag as part of the repository — and only
    what is left is split into registry and repository.
    """
    rest, _, digest = value.partition("@")
    tag = ""
    if ":" in rest.rsplit("/", 1)[-1]:
        rest, _, tag = rest.rpartition(":")
    registry, repository = split_reference(rest)
    return {
        "registry": registry,
        "repository": repository,
        "digest": digest,
        "tag": tag,
        "declares_digest": bool(digest),
        "composed": False,
    }


def image_blocks(node: object, path: list[str]) -> list[tuple[str, dict]]:
    """Every pin in a values tree, normalised to registry / repository / digest / tag.

    A mapping is a pin when it has a `repository`, keyed on that rather than on a key
    named `image`, because the key is not always that: patroni-postgresql pins its etcd
    bootstrap under `etcd.bootstrapImage`, and a nested one — the API chart's egress
    gatekeeper under `externalEndpoints.image` — is exactly the pin a flat read misses.
    A `repository` is enough; neither `digest` nor `tag` is required to notice the block,
    because a first-party image declaring neither — a chart leaving the pin to its
    listing — would otherwise pass by being invisible rather than by being pinned.

    A **string** under a key named `…image` is a pin too, and the same reasoning one
    level up: `image: ghcr.io/super-protocol/confidential-router/router-ui:main-deadbeef`
    is a first-party image pinned by tag, and recognising only mappings let it through
    with the job green and that chart simply absent from the verdict. Four charts write
    their third-party images this way today, so the form is in use here and not
    hypothetical; the existing first-party charts are safe from it only because their
    templates read `.Values.image.repository` and the string form breaks a golden — and a
    new chart brings its own goldens.
    """
    found: list[tuple[str, dict]] = []
    if isinstance(node, dict):
        if isinstance(node.get("repository"), str):
            # conversational-analyst-agent writes the host into `repository` and
            # declares no `registry` at all, which is the vendored chart's own
            # convention — so the split has to be read out of the repository when
            # the key is missing, or that image is reported under a registry it does
            # not come from.
            registry, repository = (
                (node["registry"], node["repository"])
                if node.get("registry")
                else split_reference(node["repository"])
            )
            found.append(
                (
                    ".".join(path) or ".",
                    {
                        "registry": registry,
                        "repository": repository,
                        "digest": (node.get("digest") or "").strip(),
                        "tag": str(node.get("tag") or ""),
                        "declares_digest": "digest" in node,
                        "composed": True,
                    },
                )
            )
        for key, value in node.items():
            if isinstance(value, str) and str(key).lower().endswith("image"):
                found.append((".".join(path + [str(key)]), parse_image_string(value)))
            found += image_blocks(value, path + [str(key)])
    elif isinstance(node, list):
        for index, value in enumerate(node):
            found += image_blocks(value, path + [f"[{index}]"])
    return found


def declared_version(document: object) -> str:
    """The `version` of a listing's `metadata` or of a `Chart.yaml`, as a string.

    YAML will hand back `0.1.6` as a float and `1.2.3` as a string, so an unquoted
    version has to be stringified here rather than interpolated and hoped over —
    a failure line reading `listing cohort-agent 0.1` would be worse than one
    naming no version at all.
    """
    version = (document or {}).get("version") if isinstance(document, dict) else None
    return "" if version is None else str(version).strip()


def chart_pins(root: Path, chart: str) -> list[Pin]:
    values_path = root / "charts" / chart / "values.yaml"
    if not values_path.exists():
        return []
    values = yaml.safe_load(values_path.read_text()) or {}
    pins = []
    for key, pin in image_blocks(values, []):
        pins.append(Pin(origin=f"charts/{chart}/values.yaml", key=key, chart=chart, **pin))
    return pins


def listing_pins(listing: str, definition: dict) -> list[Pin]:
    """The `images:` allow-list of every component.

    This is the list the cloud enforces at deploy time — the render path refuses a
    manifest naming an image that is not in it (marketplace specification §2.7) —
    so an unattested digest here is the production exposure, whatever the chart
    says. `declared_images.py` already holds the two files to the same digest; this
    reads both so the gate does not depend on that check having run.
    """
    pins = []
    for component in definition.get("components") or []:
        for index, image in enumerate(component.get("images") or []):
            # `name` is a repository in the specification, but parsing it the same way
            # a chart's string pin is parsed costs nothing and keeps a stray tag or
            # digest in it from becoming part of the repository.
            named = parse_image_string(str(image.get("name") or ""))
            pins.append(
                Pin(
                    origin=f"apps/{listing}/app.yaml",
                    key=f"components[{component.get('name')}].images[{index}]",
                    registry=named["registry"],
                    repository=named["repository"],
                    digest=(image.get("digest") or named["digest"] or "").strip(),
                    tag="",
                    declares_digest=True,  # the specification has no tag here: an entry is a digest
                    component=str(component.get("name")),
                )
            )
    return pins


def read_catalog(root: Path) -> Catalog:
    """One bundle per listing, plus one per chart no listing bundles yet.

    The second half is not decoration: publish-charts.yml publishes every chart
    with a Chart.yaml whether or not a listing references it, and a chart is
    installable from that repository on its own.
    """
    catalog = Catalog()
    bundled_charts: set[str] = set()

    for app_yaml in sorted((root / "apps").glob("*/app.yaml")):
        listing = app_yaml.parent.name
        definition = yaml.safe_load(app_yaml.read_text()) or {}
        bundle = Bundle(name=listing, kind="listing", version=declared_version(definition.get("metadata")))
        own = listing_pins(listing, definition)
        bundle.pins += own
        declared: dict[str, set[str]] = {}
        for pin in own:
            if pin.digest:
                declared.setdefault(pin.component, set()).add(pin.name)
        for component in definition.get("components") or []:
            chart = ((component.get("source") or {}).get("chart")) or ""
            if chart and (root / "charts" / chart / "values.yaml").exists():
                bundled_charts.add(chart)
                bundle.pins += chart_pins(root, chart)
                name = str(component.get("name"))
                catalog.installers.setdefault(chart, []).append(
                    Installer(listing, name, frozenset(declared.get(name, ())))
                )
        catalog.bundles.append(bundle)

    for values_path in sorted((root / "charts").glob("*/values.yaml")):
        chart = values_path.parent.name
        if chart in bundled_charts:
            continue
        chart_yaml = values_path.parent / "Chart.yaml"
        version = declared_version(yaml.safe_load(chart_yaml.read_text())) if chart_yaml.exists() else ""
        catalog.bundles.append(Bundle(name=chart, kind="chart", version=version, pins=chart_pins(root, chart)))

    return catalog


# --------------------------------------------------------------------------- #
# Attestations
# --------------------------------------------------------------------------- #


def parse_attestations(payload: list) -> list[Attestation]:
    parsed = []
    for entry in payload:
        result = entry["verificationResult"]
        certificate = result["signature"]["certificate"]
        statement = result["statement"]
        dependencies = statement["predicate"]["buildDefinition"].get("resolvedDependencies") or []
        parsed.append(
            Attestation(
                subjects=[
                    (subject.get("name", ""), "sha256:" + (subject.get("digest") or {}).get("sha256", ""))
                    for subject in statement.get("subject") or []
                ],
                commit=certificate.get("sourceRepositoryDigest", ""),
                predicate_commits=[
                    commit
                    for dependency in dependencies
                    if (commit := (dependency.get("digest") or {}).get("gitCommit"))
                ],
                workflow=certificate.get("buildConfigURI", ""),
            )
        )
    return parsed


def trim(payload: list) -> list:
    """Only the fields a verdict reads, so a recorded replay is reviewable.

    `gh attestation verify --format json` is 14 KB of signed bundle per image. A
    fixture carrying all of it is a fixture nobody reads.
    """
    kept = []
    for entry in payload:
        result = entry["verificationResult"]
        statement = result["statement"]
        kept.append(
            {
                "verificationResult": {
                    "signature": {"certificate": result["signature"]["certificate"]},
                    "statement": {
                        "subject": statement.get("subject"),
                        "predicateType": statement.get("predicateType"),
                        "predicate": {
                            "buildDefinition": {
                                "resolvedDependencies": statement["predicate"]["buildDefinition"].get(
                                    "resolvedDependencies"
                                )
                            }
                        },
                    },
                }
            }
        )
    return kept


class Verifier:
    """`gh attestation verify`, once per distinct reference, with the answers kept."""

    def __init__(self, recorded: dict | None = None):
        self.recorded = recorded
        self.answers: dict[str, tuple[list[Attestation] | None, str]] = {}
        # What a live lookup returned, before it was reduced to a verdict, so
        # `--record` writes a replay file out of the run that just happened rather
        # than asking ghcr.io the same questions a second time.
        self.raw: dict[str, dict] = {}

    def __call__(self, reference: Reference) -> tuple[list[Attestation] | None, str]:
        if str(reference) not in self.answers:
            self.answers[str(reference)] = self.lookup(reference)
        return self.answers[str(reference)]

    def lookup(self, reference: Reference) -> tuple[list[Attestation] | None, str]:
        if self.recorded is not None:
            entry = self.recorded.get(str(reference))
            if entry is None:
                return None, "no recorded attestation for this reference"
            if "error" in entry:
                return None, entry["error"]
            return parse_attestations(entry["attestations"]), ""

        errors = []
        for transport, flags in TRANSPORTS:
            payload, error = self.run_gh(reference, flags)
            if payload is None:
                errors.append(f"via the {transport}: {error}")
                continue
            try:
                parsed = parse_attestations(payload)
            except (KeyError, IndexError) as problem:
                errors.append(f"via the {transport}: unreadable attestation output: {problem}")
                continue
            self.raw[str(reference)] = {"attestations": trim(payload)}
            return parsed, ""

        error = "; ".join(errors)
        self.raw[str(reference)] = {"error": error}
        return None, error

    @staticmethod
    def run_gh(reference: Reference, flags: list[str]) -> tuple[list | None, str]:
        completed = subprocess.run(
            ["gh", "attestation", "verify", f"oci://{reference}", "--repo", reference.source_repository,
             "--format", "json", *flags],
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            message = (completed.stderr or completed.stdout).strip().splitlines()
            return None, (message[-1].strip() if message else "gh attestation verify failed")
        try:
            return json.loads(completed.stdout), ""
        except json.JSONDecodeError as problem:
            return None, f"unreadable attestation output: {problem}"

    def record(self) -> dict:
        """The lookups this run made, as a replay file."""
        return self.raw


# --------------------------------------------------------------------------- #
# The verdict
# --------------------------------------------------------------------------- #


@dataclass
class Verdict:
    pin: Pin
    status: str  # "ok", "listing-pinned", "third-party" or "FAIL"
    # Every source commit the attestations of this digest name, sorted. Plural because
    # one digest can honestly have several: a build that comes out byte for byte the same
    # at a later commit is attested again under that commit, and both statements are true
    # of the same bytes. See `verify_pin`.
    commits: tuple[str, ...] = ()
    workflow: str = ""
    detail: str = ""

    @property
    def commit(self) -> str:
        """The commit(s) to print. One for almost every pin; several for a reproduced build."""
        return ", ".join(self.commits)


def verify_listing_pinned(pin: Pin, reference: Reference, installers: list[Installer]) -> Verdict:
    """The verdict for a first-party chart pin that names no version at all.

    `listing-pinned`, not `ok`: nothing is traced here. What an attestation can be traced
    from is the listing's own entry for the same repository, which that listing's bundle
    carries and this gate verifies beside this pin — so the verdict says where the pin is,
    and the pin is checked where it is.

    Every installer, not any. A chart installed by two components and declared by one of
    them is unpinned in the other's deployment, where the marketplace has no digest to
    rewrite the render to. A chart no listing installs at all is unpinned outright:
    publish-charts.yml publishes it and it is installable from the chart repository on its
    own, with nothing above it to supply what it left out.
    """
    unpinned = f"{reference.name} is first-party and declares no digest"
    if not installers:
        return Verdict(pin, "FAIL", detail=f"{unpinned}, and no listing installs chart {pin.chart} to declare one")
    undeclared = [installer for installer in installers if reference.name not in installer.declared]
    if undeclared:
        return Verdict(
            pin,
            "FAIL",
            detail=f"{unpinned}, and neither does {', '.join(installer.where for installer in undeclared)}",
        )
    return Verdict(
        pin,
        "listing-pinned",
        detail=PINNED_BY + ", ".join(installer.where for installer in installers),
    )


def verify_pin(pin: Pin, verifier: Verifier, installers: list[Installer]) -> Verdict:
    reference = pin.reference

    # 1. The pin is a digest at all.
    if not pin.digest:
        # A chart naming neither a digest nor a tag is not an image left unpinned: it is a
        # chart leaving the pin to its listing (ADR-007 item 4 in `cohort-agent`). The
        # listing declares the digests, the marketplace rewrites the rendered spec to
        # them, and the chart fails a render that has neither rather than defaulting to a
        # version nobody named. A tag here is the other thing entirely — a version this
        # chart does name, and the one it would pull — so it keeps failing below. So does
        # a bare string: `image: ghcr.io/super-protocol/…/node` renders as those bytes and
        # pulls `:latest`, with no template in the path to notice what is missing.
        if pin.chart and pin.composed and not pin.tag:
            placeholder = Reference(pin.registry, pin.repository, PLACEHOLDER_DIGEST)
            if placeholder.first_party:
                return verify_listing_pinned(pin, placeholder, installers)
        if not pin.declares_digest:
            # A vendored subchart naming its own image by tag is the vendor's
            # contract and the listing rewrites it; ours are never left that way.
            placeholder = Reference(pin.registry, pin.repository, PLACEHOLDER_DIGEST)
            if placeholder.first_party:
                return Verdict(pin, "FAIL", detail=f"{placeholder.name} is first-party and declares no digest")
            return Verdict(pin, "third-party", detail=f"no digest declared; tag {pin.tag or '(none)'}")
        return Verdict(pin, "FAIL", detail=f"digest is empty — what is pinned is the tag {pin.tag or '(none)'}")
    if pin.digest == PLACEHOLDER_DIGEST:
        return Verdict(pin, "FAIL", detail="digest is the all-zero placeholder")
    if reference is None:
        return Verdict(pin, "FAIL", detail=f"digest is not a sha256 reference: {pin.digest}")

    # 2. Third-party images are seen, not vouched for.
    if not reference.first_party:
        return Verdict(pin, "third-party", detail="not published by Super-Protocol; no attestation expected")

    # 3. The attestation.
    attestations, error = verifier(reference)
    if attestations is None:
        return Verdict(pin, "FAIL", detail=f"attestation verification failed: {error}")
    if not attestations:
        return Verdict(pin, "FAIL", detail=f"no attestation for {reference} in {reference.source_repository}")

    for attestation in attestations:
        if not attestation.commit:
            # Without `sourceRepositoryDigest` there is no revision to report, and
            # a verdict that says "attested" beside an empty commit is worse than
            # one that says it could not tell.
            return Verdict(pin, "FAIL", detail="the attestation's signing certificate names no source commit")
        # The subject the pin names has to be among them, under the name the pin
        # declares. Searching rather than reading `subject[0]` so an attestation over
        # several artefacts cannot be rejected for listing ours second — and cannot be
        # accepted for listing something else first.
        if (reference.name, pin.digest) not in attestation.subjects:
            carried = ", ".join(f"{name}@{digest}" for name, digest in attestation.subjects) or "nothing"
            return Verdict(
                pin,
                "FAIL",
                detail=f"the attestation's subject is {carried}, the pin declares {reference.name}@{pin.digest}",
            )

        # The predicate's own account of the commit, every entry of it. An
        # attestation that names no `gitCommit` anywhere fails rather than skipping
        # the comparison: a guarantee that turns itself off when the field it reads
        # moves is not one.
        if not attestation.predicate_commits:
            return Verdict(
                pin,
                "FAIL",
                detail="the attestation's predicate resolves no source commit, so there is nothing to cross-check",
            )
        disagreeing = sorted({commit for commit in attestation.predicate_commits if commit != attestation.commit})
        if disagreeing:
            return Verdict(
                pin,
                "FAIL",
                detail=(
                    f"the signing certificate attests commit {attestation.commit} and the build's own "
                    f"predicate claims {', '.join(disagreeing)}"
                ),
            )

    # One digest, several source revisions, and every one of them carried: a build that
    # came out byte for byte the same at a later commit is attested again under that
    # commit, and both statements are true of the same bytes.
    #
    # This used to be a failure, on the reading that "the revision this digest came from"
    # then has no single answer. It is not the re-pushed release SUP-316 is about — that
    # one re-points a *tag* at freshly built bytes, which is a different digest and
    # reaches this gate as a digest nothing attests. What it is, is `cohort-agent`: its
    # `.dockerignore` excludes `listing/` and `docs/`, the Images workflow runs on every
    # push to `main`, and so the commit that re-pins the listing rebuilds the images it
    # has just pinned from a byte-identical context — `gate` and `node` of 0.1.8 came out
    # the same and were attested a second time, two days before the catalog mirrored them
    # (SUP-1396). Failing that is failing a *reproducible build*, which is the one
    # property this whole gate would like our images to have.
    #
    # What is not weakened: every attestation in the list has already been held to the
    # declared subject under the declared name, to a signing certificate that names a
    # commit, and to a predicate that agrees with it. They are read from one source
    # repository, because that is what the lookup derived from the image path. So the
    # claim a reviewer reads is still exactly as strong per attestation; it is now "built
    # at any of these revisions of this repository" rather than "at this one". Where that
    # matters is the train below, which asks whether the bundle shares a revision — and
    # takes the sets rather than the single answer it used to assume.
    commits = tuple(sorted({attestation.commit for attestation in attestations}))
    return Verdict(pin, "ok", commits=commits, workflow=attestations[0].workflow)


@dataclass
class Train:
    """The attested pins of one bundle from one source repository, and the revisions they share.

    One bundle is one source revision — per source repository: a listing bundling images
    from two repositories of ours cannot share a commit between them, and holding it to
    one would be wrong rather than strict.

    `shared` is the intersection of the pins' own commit sets, not a single commit each
    of them must name. A digest attested at two revisions — the same bytes, built again
    from a byte-identical context — is one pin that two revisions are true of, so the
    question "could this bundle have been built from one revision" is answered by whether
    anything is left after intersecting, and not by whether every set has one member. An
    empty intersection is the half-rebased re-pin this gate exists to catch, and stays a
    failure; `cohort-agent` 0.1.8, whose `gate` and `node` were rebuilt byte for byte by
    the commit that re-pinned the listing, is not one and used to read as four (SUP-1396).
    """

    verdicts: list[Verdict] = field(default_factory=list)
    shared: tuple[str, ...] = ()


def trains_of(verdicts: list[Verdict]) -> dict[str, Train]:
    trains: dict[str, Train] = {}
    for verdict in verdicts:
        if verdict.status != "ok" or not verdict.pin.reference:
            continue
        trains.setdefault(verdict.pin.reference.source_repository, Train()).verdicts.append(verdict)
    for train in trains.values():
        shared = set(train.verdicts[0].commits)
        for verdict in train.verdicts[1:]:
            shared &= set(verdict.commits)
        train.shared = tuple(sorted(shared))
    return trains


def traced_to(bundle: Bundle, trains: dict[str, Train], pin: Pin) -> str:
    """What the rest of this bundle traced to in the same source repository, for a failure line.

    The one fact that tells the two shapes of break apart, and the reason a reader had
    to open the files to get it. A digest that fails beside siblings all attested to one
    commit is a stale or half-rebased re-pin, and that commit is where the re-pin
    stopped. A digest that fails with no attested sibling at all is a whole listing
    version nothing vouches for — `cohort-agent` 0.1.6 declared digests built at a commit
    before this repository attested anything (SUP-1305), so all four failed at once and
    the log read as four unrelated registry errors (SUP-1396).

    Only for a pin that is a real first-party digest: one that declares no digest, or
    none this gate would look up, has no commit to be missing and the clause would say
    nothing about it.
    """
    reference = pin.reference
    if reference is None or not reference.first_party:
        return ""
    train = trains.get(reference.source_repository)
    if train is None:
        return f"; no pin of this {bundle.kind} traces to a commit in {reference.source_repository}"
    traced = sorted({commit for verdict in train.verdicts for commit in verdict.commits})
    return f"; the rest of this {bundle.kind} traces to {', '.join(traced)}"


def verify(root: Path, verifier: Verifier) -> tuple[list[tuple[Bundle, list[Verdict]]], list[str]]:
    results = []
    failures: list[str] = []

    catalog = read_catalog(root)
    for bundle in catalog.bundles:
        verdicts = [verify_pin(pin, verifier, catalog.installers.get(pin.chart, [])) for pin in bundle.pins]
        results.append((bundle, verdicts))
        trains = trains_of(verdicts)

        for verdict in verdicts:
            if verdict.status == "FAIL":
                failures.append(
                    f"{bundle.where} — {verdict.pin.where}: {verdict.detail}"
                    + traced_to(bundle, trains, verdict.pin)
                )

        for source_repository, train in trains.items():
            if not train.shared:
                failures.append(
                    f"{bundle.where} — pins from {source_repository} share no source commit, "
                    f"so this {bundle.kind} was never built from one revision:\n"
                    + "\n".join(
                        f"      {verdict.commit}  {verdict.pin.where} → {verdict.pin.reference}"
                        for verdict in sorted(train.verdicts, key=lambda verdict: verdict.commits)
                    )
                )

    return results, failures


# --------------------------------------------------------------------------- #
# Reporting
# --------------------------------------------------------------------------- #

SYMBOL = {"ok": "ok  ", "listing-pinned": "→   ", "third-party": "--  ", "FAIL": "FAIL"}


def signer(verdict: Verdict) -> str:
    return verdict.workflow.split("/.github/workflows/")[-1] if verdict.workflow else "—"


def report(results: list[tuple[Bundle, list[Verdict]]], failures: list[str]) -> str:
    """The verdict in Markdown, for the job summary.

    Sections rather than one table of everything: the failures, then what was attested,
    then the chart pins their listing carries, then what was not attested at all. A
    reviewer's question is "which revision is this train, and did anything go unvouched
    for" — and a flat table where six attested pins sit among fifty third-party rows
    answers it by making them look alike.
    """
    lines = ["## Image pin provenance", ""]

    if failures:
        lines += [f"**{len(failures)} failure(s).** Nothing below is a verdict on a pin that failed.", ""]
        for failure in failures:
            lines.append(f"- {failure}".replace("\n", "<br>"))
        lines.append("")
    else:
        lines += ["Every first-party pin traces to an attested commit, and every bundle shares one it could have been built from.", ""]

    lines += ["### Attested — first-party images, digest → attestation → commit", ""]
    attested = False
    for bundle, verdicts in results:
        trains = trains_of(verdicts)
        if not trains:
            continue
        attested = True
        version = f" `{bundle.version}`" if bundle.version else ""
        for source_repository, train in sorted(trains.items()):
            heading = ", ".join(train.shared)
            lines += [f"**{bundle.kind} `{bundle.name}`**{version} — {source_repository} @ `{heading}`", ""]
            # The heading is the revision the whole bundle shares; the column is each pin's
            # own, because they are not always the one. A digest rebuilt byte for byte at a
            # later commit carries both, and a row that showed only the shared one would
            # hide the second attestation a reader is entitled to see.
            lines += [
                "| Pinned at | Image | Digest | Attested at | Signer workflow |",
                "| --- | --- | --- | --- | --- |",
            ]
            for verdict in sorted(train.verdicts, key=lambda verdict: verdict.pin.where):
                lines.append(
                    f"| `{verdict.pin.where}` | `{verdict.pin.reference.name}` | "
                    f"`{verdict.pin.digest}` | `{verdict.commit}` | `{signer(verdict)}` |"
                )
            lines.append("")
    if not attested:
        lines += ["None.", ""]

    deferred = sorted(
        {
            (verdict.pin.where, verdict.pin.name, verdict.detail.removeprefix(PINNED_BY))
            for _, verdicts in results
            for verdict in verdicts
            if verdict.status == "listing-pinned"
        }
    )
    if deferred:
        # Its own heading rather than a row among the attested ones: these pins are not
        # attested here and saying so is the point. The listing that carries the digest is
        # named, because the next question is "then where is it pinned" and the answer is
        # a file and a key path away.
        lines += [
            "### Pinned by the listing — first-party chart pins the listing declares and this gate traces there",
            "",
            "| Pinned at | Image | Declared by |",
            "| --- | --- | --- |",
        ]
        for where, name, by in deferred:
            lines.append(f"| `{where}` | `{name}` | `{by}` |")
        lines.append("")

    unattested = sorted(
        {
            (verdict.pin.name, verdict.pin.digest, verdict.detail)
            for _, verdicts in results
            for verdict in verdicts
            if verdict.status == "third-party"
        }
    )
    lines += [
        "<details><summary>"
        f"Not attested — {len(unattested)} third-party image(s) this gate saw and does not vouch for"
        "</summary>",
        "",
        "| Image | Digest | Why |",
        "| --- | --- | --- |",
    ]
    for name, digest, detail in unattested:
        lines.append(f"| `{name}` | `{digest or '—'}` | {detail} |")
    lines += ["", "</details>", ""]

    return "\n".join(lines) + "\n"


def print_console(results: list[tuple[Bundle, list[Verdict]]], failures: list[str]) -> None:
    for bundle, verdicts in results:
        if not verdicts:
            continue
        print(f"\n{bundle.where}")
        for verdict in verdicts:
            pin = verdict.pin
            reference = f"{pin.name}@{pin.digest or '(no digest)'}"
            if verdict.status == "third-party":
                # One line: the gate's statement about these is that it has none.
                print(f"  {SYMBOL[verdict.status]} {reference}")
                continue
            print(f"  {SYMBOL[verdict.status]} {pin.where}")
            print(f"        {reference}")
            print(f"        {verdict.commit + '  ' + signer(verdict) if verdict.commit else verdict.detail}")
    print()
    if failures:
        print(f"verify-pins: {len(failures)} failure(s)\n")
        for failure in failures:
            print(f"  FAIL  {failure}")
        print()
    else:
        print("verify-pins: every first-party pin traces to an attested commit.\n")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", default=".", help="repository root to read apps/ and charts/ from")
    parser.add_argument("--attestations", help="replay recorded attestations instead of calling gh (no network)")
    parser.add_argument("--record", help="write the live lookups of this run to a replay file")
    parser.add_argument("--summary", help="write the Markdown table here (defaults to $GITHUB_STEP_SUMMARY)")
    arguments = parser.parse_args(argv)

    if arguments.record and arguments.attestations:
        parser.error("--record writes what a live run looked up; it has nothing to write from a replay")

    recorded = json.loads(Path(arguments.attestations).read_text()) if arguments.attestations else None
    verifier = Verifier(recorded)

    results, failures = verify(Path(arguments.root), verifier)

    print_console(results, failures)

    summary = arguments.summary or os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(report(results, failures))

    if arguments.record:
        Path(arguments.record).write_text(json.dumps(verifier.record(), indent=2, sort_keys=True) + "\n")
        print(f"recorded {len(verifier.answers)} lookup(s) to {arguments.record}")

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
