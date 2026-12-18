#!/usr/bin/env python3
"""
The five things swarm-speech-server has to get right that a golden diff cannot
state, asked of the render rather than of the values file.

    charts/tests/speech_server.py                      # the default case
    charts/tests/speech_server.py <values.yaml>

1. No GPU anywhere. This is the listing's distinguishing claim — Whisper on CPU
   in the router's own cloud, with the card left to the generation model — and it
   is one word in a render away from being false. `runtimeClassName: nvidia`, an
   `nvidia.com/gpu` request of any value, a `-cuda` image tag: each of them
   renders, lints and goldens perfectly.

   Note that an `nvidia.com/gpu: "0"` is a failure here too, and deliberately so,
   while in `text-embeddings-server` the same zero is required. That chart is a
   *component* that can be installed into a cluster space holding a card, where a
   LimitRange would default a missing GPU request to the reserved count; this one
   is a listing of its own whose space reserves no GPU at all. If this chart ever
   gains a component shape, that zero comes back and this check has to be split.

2. The weights the engine finds are the weights the manifest pinned. Three paths
   have to agree, and they are written in three different places: the fetcher's
   `WEIGHTS_DIR`, the engine's `HF_HUB_CACHE`, and the `subPath` of the second
   mount that makes a one-word model id resolve to a local directory. A
   disagreement between any two of them is a pod that starts, passes its probes
   and serves nothing — or worse, one that serves a model the ConfigMap did not
   name.

3. Ready means the model is loaded. The chart's reason for an exec probe instead
   of `httpGet /health` is that this engine authenticates `/health` too, so an
   HTTP probe would need the key in the pod spec in clear, and that `/health`
   answers 200 long before any model is resident. Both halves are undone by one
   person "simplifying" the probes, so: no probe is an httpGet, every probe runs
   the health script, and the startup probe is the one that loads.

4. The key never leaves the Secret. By reference in the one place it is used, and
   nowhere in an argument, a literal env value or a ConfigMap.

5. Exactly the two claimed routes are published, each reaching the Service that
   exists, on a path type that does not quietly widen them. `Prefix` on
   `/v1/models` would also route `/v1/models/{id}`, where the engine serves a
   `POST` that downloads a model from Hugging Face and a `DELETE` that
   `rmtree`s one — refused in this deployment by offline mode and by the
   read-only mounts, but refused by a mount flag rather than by not being
   published.
"""

from __future__ import annotations

import subprocess
import sys

import yaml

CHART = "charts/swarm-speech-server"
DEFAULT_CASE = "charts/tests/cases/speech-whisper-turbo.yaml"
# Exactly what the listing says it serves. Not a subset: a route that appears
# here without appearing in the listing's own text is a published surface
# nobody documented.
PUBLISHED = ["/v1/audio/transcriptions", "/v1/models"]
HEALTH_SCRIPT = "/opt/speech/engine-health.py"


def one(docs: list[dict], kind: str) -> dict:
    found = [doc for doc in docs if doc["kind"] == kind]
    if len(found) != 1:
        sys.exit(f"expected exactly one {kind}, found {len(found)}")
    return found[0]


def env_of(container: dict) -> dict[str, dict]:
    return {entry["name"]: entry for entry in container.get("env") or []}


def check_no_gpu(docs: list[dict], raw: str) -> str:
    pod = one(docs, "Deployment")["spec"]["template"]["spec"]
    if "runtimeClassName" in pod:
        sys.exit(f"the pod sets runtimeClassName: {pod['runtimeClassName']!r}")
    if "nodeSelector" in pod or "tolerations" in pod:
        sys.exit("the pod carries placement rules; a CPU workload needs none here")
    for container in (pod.get("initContainers") or []) + pod["containers"]:
        for section in ("requests", "limits"):
            for key in (container.get("resources") or {}).get(section, {}):
                if "gpu" in key:
                    sys.exit(f"{container['name']} declares {key} in {section}")
        if "cuda" in str(container["image"]).lower():
            sys.exit(f"{container['name']} runs a CUDA image: {container['image']}")
    if "nvidia" in raw.lower():
        line = next(l for l in raw.splitlines() if "nvidia" in l.lower())
        sys.exit(f"the render mentions nvidia: {line.strip()!r}")
    return "no runtimeClassName, no GPU resource, no CUDA image, no mention of nvidia"


def check_weights_paths(docs: list[dict]) -> str:
    configmap = one(docs, "ConfigMap")
    manifest = yaml.safe_load(configmap["data"]["manifest.json"])
    pod = one(docs, "Deployment")["spec"]["template"]["spec"]
    fetcher = pod["initContainers"][0]
    engine = pod["containers"][0]

    weights_dir = env_of(fetcher)["WEIGHTS_DIR"]["value"]
    cache_dir = env_of(engine)["HF_HUB_CACHE"]["value"]
    model_id = env_of(engine)["SPEECH_MODEL_ID"]["value"]
    revision = manifest["revision"]

    # The layout the engine's own model discovery reads an id out of.
    expected = f"{cache_dir}/models--{model_id}/snapshots/{revision}"
    if weights_dir != expected:
        sys.exit(f"the fetcher writes to {weights_dir}, which is not {expected}")

    # The engine has to be told the same repository the fetcher was.
    if env_of(fetcher)["WEIGHTS_REPO"]["value"] != manifest["repo"]:
        sys.exit("the fetcher's WEIGHTS_REPO is not the manifest's repo")

    # Both of the engine's mounts of the one volume, and the second one's subPath.
    mounts = {m["mountPath"]: m for m in engine["volumeMounts"]}
    volume_root = cache_dir.rsplit("/", 1)[0]
    if volume_root not in mounts or not mounts[volume_root].get("readOnly"):
        sys.exit(f"the engine does not mount {volume_root} read-only")
    model_dir = next((path for path, m in mounts.items()
                      if m.get("subPath", "").endswith(f"snapshots/{revision}")), None)
    if model_dir is None:
        sys.exit("the engine has no second mount of the snapshot directory, so a one-word "
                 "model id would be resolved as a hub repository and refused")
    if not model_dir.endswith(f"/{model_id}"):
        sys.exit(f"the snapshot is mounted at {model_dir}, which does not end in the model id "
                 f"{model_id!r} — faster-whisper resolves the id as a directory NAME")
    if not mounts[model_dir].get("readOnly"):
        sys.exit(f"{model_dir} is mounted writable")
    if mounts[model_dir]["subPath"] != weights_dir[len(volume_root) + 1:]:
        sys.exit(f"the subPath {mounts[model_dir]['subPath']} is not where the fetcher wrote")

    # Offline, so nothing the manifest did not name can reach the engine.
    for name in ("HF_HUB_OFFLINE", "TRANSFORMERS_OFFLINE"):
        if env_of(engine).get(name, {}).get("value") != "1":
            sys.exit(f"{name} is not 1: the engine could fetch a model at request time")

    files = ", ".join(sorted(entry["path"] for entry in manifest["files"]))
    return f"{model_id} ← {manifest['repo']}@{revision[:12]} ({files})"


def check_readiness(docs: list[dict]) -> str:
    configmap = one(docs, "ConfigMap")
    if "engine-health.py" not in configmap["data"]:
        sys.exit("the health script is not in the attested ConfigMap")
    engine = one(docs, "Deployment")["spec"]["template"]["spec"]["containers"][0]
    for probe in ("startupProbe", "readinessProbe", "livenessProbe"):
        spec = engine.get(probe)
        if not spec:
            sys.exit(f"there is no {probe}")
        if "httpGet" in spec:
            sys.exit(f"{probe} is an httpGet: with a key set this engine authenticates "
                     f"/health too, so the key would have to be in this pod spec in clear")
        command = spec["exec"]["command"]
        if HEALTH_SCRIPT not in command:
            sys.exit(f"{probe} does not run {HEALTH_SCRIPT}: {command}")
        if spec.get("timeoutSeconds", 1) < 10:
            sys.exit(f"{probe} has timeoutSeconds {spec.get('timeoutSeconds', 1)}; an exec "
                     f"probe against a busy inference server needs more than the 1 s default")
    if "--load" not in engine["startupProbe"]["exec"]["command"]:
        sys.exit("the startup probe does not load the model, so Ready would mean 'the HTTP "
                 "server answers' and the first real caller would pay the load")
    for probe in ("readinessProbe", "livenessProbe"):
        if "--load" in engine[probe]["exec"]["command"]:
            sys.exit(f"{probe} loads the model: a probe that can take minutes is a probe "
                     f"the kubelet times out, and liveness would then restart the pod")
    return "startup loads and transcribes once; readiness and liveness only ask if it is resident"


def check_key(docs: list[dict], raw: str) -> str:
    secret = one(docs, "Secret")
    key = secret["stringData"]["api-key"]
    engine = one(docs, "Deployment")["spec"]["template"]["spec"]["containers"][0]
    reference = env_of(engine).get("API_KEY", {}).get("valueFrom", {}).get("secretKeyRef")
    if not reference:
        sys.exit("API_KEY does not come from a secretKeyRef")
    if reference["name"] != secret["metadata"]["name"]:
        sys.exit(f"API_KEY references {reference['name']}, not {secret['metadata']['name']}")
    for doc in docs:
        if doc["kind"] == "Secret":
            continue
        if key in yaml.safe_dump(doc):
            sys.exit(f"the key appears in a {doc['kind']} outside the Secret")
    if "args" in engine or "command" in engine:
        sys.exit("the engine takes arguments; this image needs none and an argument is "
                 "published in the evidence snapshot in clear")
    return f"by reference only, from Secret/{secret['metadata']['name']}"


def check_published(docs: list[dict]) -> str:
    ingress = one(docs, "Ingress")
    rules = ingress["spec"]["rules"]
    if len(rules) != 1:
        sys.exit(f"the Ingress has {len(rules)} rules; the exclusion pointers index the first")
    paths = [entry["path"] for entry in rules[0]["http"]["paths"]]
    if paths != PUBLISHED:
        sys.exit(f"the Ingress publishes {paths}, not {PUBLISHED}")
    widened = [entry["path"] for entry in rules[0]["http"]["paths"]
               if entry["pathType"] != "Exact"]
    if widened:
        sys.exit(f"{widened} are published as a prefix: /v1/models as a prefix also routes "
                 f"/v1/models/{{id}}, where this engine serves a POST that downloads a model "
                 f"from Hugging Face and a DELETE that rmtrees one")
    service = one(docs, "Service")
    port = service["spec"]["ports"][0]["port"]
    for entry in rules[0]["http"]["paths"]:
        if entry["backend"]["service"]["name"] != service["metadata"]["name"]:
            sys.exit(f"{entry['path']} is routed to a Service that does not exist")
        if entry["backend"]["service"]["port"]["number"] != port:
            sys.exit(f"{entry['path']} is routed to port "
                     f"{entry['backend']['service']['port']['number']}, not {port}")
    if "swarm.io/exclude-evidence-fields" not in ingress["metadata"]["annotations"]:
        sys.exit("the hostname is not excluded from the evidence snapshot")
    if ingress["spec"].get("ingressClassName") in (None, ""):
        sys.exit("the Ingress names no class: it would be created, its DNS written, and "
                 "nothing would serve it (marketplace trap 1)")
    return ", ".join(paths)


def main() -> int:
    values = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_CASE
    result = subprocess.run(
        ["helm", "template", "ss", CHART, "--namespace", "speech-server", "--values", values],
        capture_output=True, text=True,
    )
    if result.returncode != 0:
        sys.exit(f"render failed:\n{result.stderr or result.stdout}")
    raw = result.stdout
    docs = [doc for doc in yaml.safe_load_all(raw) if doc]

    for label, outcome in (
        ("no GPU anywhere", check_no_gpu(docs, raw)),
        ("the weights are the manifest's", check_weights_paths(docs)),
        ("ready means loaded", check_readiness(docs)),
        ("the key stays in the Secret", check_key(docs, raw)),
        ("published routes", check_published(docs)),
    ):
        print(f"  ok    {label}: {outcome}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
