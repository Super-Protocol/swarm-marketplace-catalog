#!/usr/bin/env python3
"""A kept `evidence.expectedDigest` means the deployment still renders the same thing.

    apps/tests/digest_render.py                      # every definition in apps/
    apps/tests/digest_render.py --self-test          # the rules, over fixtures
    BASE_REF=<sha-or-branch> apps/tests/digest_render.py

`evidence.expectedDigest` is a measured number: two deployments of ONE version produced it,
and the marketplace holds every later deployment of that version to it — the gate admits a
client only when the digest its cloud published equals the declared one. Which means the
number is a claim about a render, not about a listing, and it stops being true the moment the
render moves.

There are two ways to make it untrue, and this check is about both:

  * **Carry a digest forward over a changed render.** Bump a chart version or re-pin an image,
    leave the digest alone, and every deployment of the new version is refused by the gate it
    was supposed to be admitted to. Nothing else here notices: the schema sees a well-formed
    digest, `versions.py` sees a bumped version, the render tests see a correct render.

  * **Declare a digest on a version that renders something else.** A digest cannot be measured
    before a version is deployed, so the number always comes from a PREDECESSOR — which is
    exactly why `confidential-s3` declared its measurement on 0.1.12 rather than on 0.1.11
    (SUP-996): 0.1.11's image pins moved twice while it was in review, and a number measured
    before the pins are final is a published claim about software the version does not ship.
    The rule that episode bought: the version that declares a measurement renders exactly what
    the measured version rendered, and nothing else.

Both reduce to one question — did anything the deployment renders change while the digest
stayed put — so both are asked the same way, against the pull request's base (`BASE_REF`, or
`origin/main`), in the shape `versions.py` already uses for its own git comparison.

**What counts as "what the deployment renders"**, deliberately narrow:

  * `components`, whole — the chart source and version, every pinned image digest, and the
    values the definition hands the chart. This is the body of it.
  * `data`, whole — a slot decides whether the cloud adds the egress sidecar's objects to the
    snapshot, and a gated deployment and an ungated one cannot share a digest at all
    (SUP-900, and `gated_digest.py` for the rest of that argument).
  * every parameter's `default` and the `value`s its static options offer — these reach the
    render through `{{ params.… }}`, so moving one moves the manifest a deployment that takes
    the defaults produces.

Everything else in a definition is free to change under a kept digest, and most of a listing
is: titles, descriptions, `ui`, `outputs`, `resources` (a cluster-space quota, not an object
in the deployment's own snapshot), and the comments. Rewriting a README and declaring a
measurement is precisely the shape of change this check is built to allow — see
`whisper-large-v3-turbo` 0.1.1 (SUP-1144), which is a digest, a version and prose, with the
chart, the image and the values untouched.

A failure here has two honest answers and no third one: re-measure the digest on two
deployments of the new render, or take the render change back out. There is no exemption
list, because a listing exempted from this check is a listing whose published number is
decoration.
"""

from __future__ import annotations

import importlib.util
import json
import pathlib
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[2]
HERE = pathlib.Path(__file__).resolve().parent

RENDER_BLOCKS = ("components", "data")


def _load(name: str):
    """A sibling check, imported by path — `apps/tests` is not a package."""
    spec = importlib.util.spec_from_file_location(name, HERE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def digest_of(document: dict) -> str | None:
    digest = ((document.get("evidence") or {}).get("expectedDigest")) or None
    return str(digest) if digest is not None else None


def render_inputs(document: dict) -> str:
    """Everything in the definition that decides what the deployment renders."""
    parameters = {}
    for parameter in document.get("parameters") or []:
        options = ((parameter.get("options") or {}).get("source") or {}).get("values") or []
        parameters[str(parameter.get("id"))] = {
            "default": parameter.get("default"),
            "options": [option.get("value") for option in options],
        }
    inputs = {block: document.get(block) for block in RENDER_BLOCKS}
    inputs["parameters"] = parameters
    # `default=str` for what YAML types and JSON does not — an unquoted date in a value block
    # parses to a datetime, and comparing two definitions should not end in a traceback.
    return json.dumps(inputs, sort_keys=True, default=str)


def problems(before: str, after: str) -> list[str]:
    old = yaml.safe_load(before) or {}
    new = yaml.safe_load(after) or {}

    was, now = digest_of(old), digest_of(new)
    if now is None or (was is not None and was != now):
        return []
    if render_inputs(old) == render_inputs(new):
        return []

    version = str((new.get("metadata") or {}).get("version"))
    kept = "declares" if was is None else "keeps"
    measured = (
        "a digest can only have been measured on a deployment of the baseline, so declaring it "
        "here publishes a number for software this version does not ship (SUP-996)"
        if was is None
        else "every deployment of this version publishes a different digest and the gate refuses "
        "each one"
    )
    return [
        f"{version} {kept} expectedDigest {now[:16]}… and changes what the deployment renders — "
        f"{measured}",
        "re-measure the digest on two deployments of this render, or take the render change out; "
        f"the blocks this check compares are {', '.join(RENDER_BLOCKS)} and the parameters' "
        "defaults and option values",
    ]


# ---------------------------------------------------------------------------
# --self-test
# ---------------------------------------------------------------------------
#
# The check needs two revisions of a definition to say anything, so no run over apps/ can
# exercise more than the one transition this branch happens to make. Fixtures take the rest.

DIGEST = "a" * 64
OTHER = "b" * 64


def definition(
    *,
    version: str = "0.1.0",
    digest: str | None = DIGEST,
    chart: str = "0.1.0",
    image: str = "sha256:" + "c" * 64,
    default: str = "int8",
    options: tuple[str, ...] = ("int8", "float32"),
    slots: bool = False,
    prose: str = "the first draft",
) -> str:
    document: dict = {
        "apiVersion": "swarm.cloud/v1alpha1",
        "kind": "AppDefinition",
        "metadata": {"name": "speech", "version": version, "description": prose},
        "ui": {"sections": [{"id": "advanced", "description": prose}]},
        "parameters": [
            {
                "id": "computeType",
                "default": default,
                "options": {"source": {"type": "static", "values": [
                    {"value": value, "label": prose} for value in options
                ]}},
            }
        ],
        "resources": {"min": {"cpu": "4"}, "recommended": {"cpu": "8"}},
        "components": [
            {
                "name": "engine",
                "source": {"type": "helm", "chart": "swarm-speech-server", "version": chart},
                "images": [{"name": "ghcr.io/example/engine", "digest": image}],
                "deployment": {"values": {"base": {"model": {"id": "whisper"}}}},
            }
        ],
        "outputs": [{"id": "baseUrl", "title": prose, "value": "https://x/v1"}],
    }
    if slots:
        document["data"] = {"slots": [{"name": "corpus"}]}
    if digest is not None:
        document["evidence"] = {"expectedDigest": digest}
    return yaml.safe_dump(document, sort_keys=True)


# (label, before keywords, after keywords, the substring the verdict must contain or None)
SELF_TEST_CASES: list[tuple[str, dict, dict, str | None]] = [
    ("prose and a version under a kept digest pass — the SUP-1144 shape",
     {"digest": None}, {"version": "0.1.1", "prose": "rewritten from the measured run"}, None),
    ("a digest declared on an unchanged render passes",
     {"digest": None}, {"version": "0.1.1"}, None),
    ("a chart bump under a kept digest fails",
     {}, {"version": "0.2.0", "chart": "0.2.0"}, "changes what the deployment renders"),
    ("an image re-pin under a kept digest fails",
     {}, {"version": "0.1.1", "image": "sha256:" + "d" * 64}, "the gate refuses"),
    ("a moved parameter default under a kept digest fails",
     {}, {"version": "0.1.1", "default": "float32"}, "the gate refuses"),
    ("a new option value under a kept digest fails",
     {}, {"version": "0.1.1", "options": ("int8", "float32", "float16")},
     "changes what the deployment renders"),
    ("gaining a data slot under a kept digest fails — a gated render is a different render",
     {}, {"version": "0.1.1", "slots": True}, "the gate refuses"),
    ("a chart bump WITH a re-measured digest passes",
     {}, {"version": "0.2.0", "chart": "0.2.0", "digest": OTHER}, None),
    ("a digest declared on a changed render is told it was measured elsewhere",
     {"digest": None}, {"version": "0.1.1", "chart": "0.2.0"}, "SUP-996"),
    ("a definition with no digest at all is free of this rule",
     {"digest": None}, {"digest": None, "version": "0.2.0", "chart": "0.2.0"}, None),
    ("dropping the digest is not this check's question",
     {}, {"digest": None, "version": "0.2.0", "chart": "0.2.0"}, None),
]


def self_test() -> int:
    failures = 0
    for label, before, after, expected in SELF_TEST_CASES:
        verdict = problems(definition(**before), definition(**after))
        joined = " ".join(verdict)
        if expected is None:
            good = not verdict
        else:
            good = bool(verdict) and expected in joined
        if good:
            print(f"  ok    {label}")
        else:
            failures += 1
            print(f"  FAIL  {label}")
            print(f"        expected {expected!r}, got {joined or 'no problem'}")
    if not failures:
        print(f"  {len(SELF_TEST_CASES)} self-test case(s) behave as the header says")
    return 1 if failures else 0


def main() -> int:
    if "--self-test" in sys.argv[1:]:
        return self_test()

    versions = _load("versions")
    commit, ref = versions.baseline()
    if not commit:
        fallbacks = " or ".join(versions.FALLBACK_REFS)
        print(f"  note  no baseline revision ({fallbacks}), kept digests unchecked")
        return 0

    print(f"  note  against {ref} @ {commit[:7]}")

    failures = 0
    for path in sorted(ROOT.glob("apps/*/app.yaml")):
        relative = path.relative_to(ROOT).as_posix()
        before = versions.committed(commit, relative)
        if before is None:
            print(f"  ok    {relative} (new)")
            continue
        verdict = problems(before, path.read_text())
        if verdict:
            failures += 1
            print(f"  FAIL  {relative}")
            for problem in verdict:
                print(f"        {problem}")
        else:
            print(f"  ok    {relative}")

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
