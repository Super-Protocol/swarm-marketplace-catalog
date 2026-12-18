{{- define "swarm-speech-server.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Fixed rather than release-derived, like the other charts in this repository: the
object names are what a NOTES line, an ingress rule and a router's base URL all
have to agree on, and a release name chosen by the marketplace is not something
a listing's outputs can quote.
*/}}
{{- define "swarm-speech-server.fullname" -}}
{{- default .Chart.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "swarm-speech-server.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "swarm-speech-server.labels" -}}
helm.sh/chart: {{ include "swarm-speech-server.chart" . }}
{{ include "swarm-speech-server.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: speech-server
{{- end -}}

{{- define "swarm-speech-server.selectorLabels" -}}
app.kubernetes.io/name: {{ include "swarm-speech-server.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "swarm-speech-server.image" -}}
{{- $repo := printf "%s/%s" .Values.image.registry .Values.image.repository -}}
{{- if .Values.image.digest -}}
{{- printf "%s@%s" $repo .Values.image.digest -}}
{{- else if .Values.image.tag -}}
{{- printf "%s:%s" $repo .Values.image.tag -}}
{{- else -}}
{{- fail "image.digest is empty and image.tag is not set: every image in this chart is pinned by digest" -}}
{{- end -}}
{{- end -}}

{{- define "swarm-speech-server.secretName" -}}
{{- .Values.existingSecret | default (include "swarm-speech-server.fullname" .) -}}
{{- end -}}

{{- define "swarm-speech-server.secretKey" -}}
{{- if .Values.existingSecret -}}{{ .Values.existingSecretKey }}{{- else -}}api-key{{- end -}}
{{- end -}}

{{/*
---------------------------------------------------------------------------
The three paths the model id turns into, in one place, because a disagreement
between any two of them is a deployment that starts, passes its probes and
serves nothing.

  cacheRepo     `models--<id>`: the directory the engine's hub-cache scan reads
                the served model's id out of.
  snapshotPath  that directory's one revision, relative to the volume root.
                The fetcher writes here and the engine mounts it twice.
  modelDir      `<engine.workingDir>/<id>`: where the same bytes appear a second
                time, so that faster-whisper resolves the id as a local
                directory rather than as a hub repository it would refuse.

`model.id` is validated to contain no `/` and no `.` component, so none of these
can escape the volume.
---------------------------------------------------------------------------
*/}}
{{- define "swarm-speech-server.cacheRepo" -}}
{{- printf "models--%s" .Values.model.id -}}
{{- end -}}

{{- define "swarm-speech-server.snapshotPath" -}}
{{- printf "%s/snapshots/%s" (include "swarm-speech-server.cacheRepo" .) .Values.model.weights.revision -}}
{{- end -}}

{{/* The fetcher's WEIGHTS_DIR: the snapshot directory as the init container sees it. */}}
{{- define "swarm-speech-server.weightsDir" -}}
{{- printf "%s/%s" (trimSuffix "/" .Values.engine.cacheDir) (include "swarm-speech-server.snapshotPath" .) -}}
{{- end -}}

{{/* Where the weights volume itself is mounted: the parent of the hub cache. The
     fetcher mounts it writable and the engine read-only, and both derive it from
     the one value rather than repeating a literal. */}}
{{- define "swarm-speech-server.volumeMount" -}}
{{- dir (trimSuffix "/" .Values.engine.cacheDir) | trimSuffix "/" -}}
{{- end -}}

{{/* The snapshot directory relative to the volume root, for the second mount. */}}
{{- define "swarm-speech-server.snapshotSubPath" -}}
{{- printf "%s/%s" (base (trimSuffix "/" .Values.engine.cacheDir)) (include "swarm-speech-server.snapshotPath" .) -}}
{{- end -}}

{{- define "swarm-speech-server.modelDir" -}}
{{- printf "%s/%s" (trimSuffix "/" .Values.engine.workingDir) .Values.model.id -}}
{{- end -}}

{{/*
The weights volume's size: what the listing asked for, or — left empty — what the
manifest needs. The same arithmetic `validate` checks an explicit size against:
the manifest's bytes plus a tenth for the `.part` file being written, rounded up
to whole GiB, so it cannot be the thing that makes a download fail with the
volume full.
*/}}
{{- define "swarm-speech-server.persistenceSize" -}}
{{- if .Values.persistence.size -}}
{{- .Values.persistence.size -}}
{{- else -}}
{{- $sum := int64 ((.Values.model.weights | default dict).totalBytes | default 0) -}}
{{- if lt (int64 $sum) (int64 1) -}}
{{- fail "persistence.size is empty and the weights declare no totalBytes, so there is nothing to size the volume from" -}}
{{- end -}}
{{- $gib := int64 1073741824 -}}
{{- printf "%dGi" (div (add (mul (int64 $sum) 11) (sub (mul $gib 10) 1)) (mul $gib 10)) -}}
{{- end -}}
{{- end -}}

{{/*
The weights volume's size as bytes. Helm has no quantity parser, so the suffixes
this chart actually accepts are spelled out and anything else is refused rather
than silently read as a byte count.
*/}}
{{- define "swarm-speech-server.storageBytes" -}}
{{- $s := include "swarm-speech-server.persistenceSize" . | toString -}}
{{- $units := dict "Ki" 1024 "Mi" 1048576 "Gi" 1073741824 "Ti" 1099511627776 -}}
{{- $out := "" -}}
{{- range $suffix, $factor := $units -}}
{{- if hasSuffix $suffix $s -}}
{{- $n := trimSuffix $suffix $s -}}
{{- if not (regexMatch "^[0-9]+$" $n) -}}
{{- fail (printf "persistence.size %q: a fractional quantity is not supported here, give whole %s" $s $suffix) -}}
{{- end -}}
{{- $out = mul (int64 $n) (int64 $factor) | toString -}}
{{- end -}}
{{- end -}}
{{- if not $out -}}
{{- if regexMatch "^[0-9]+$" $s -}}
{{- $out = $s -}}
{{- else -}}
{{- fail (printf "persistence.size %q: expected a whole number of bytes or a Ki/Mi/Gi/Ti quantity" $s) -}}
{{- end -}}
{{- end -}}
{{- $out -}}
{{- end -}}

{{- define "swarm-speech-server.humanBytes" -}}
{{- printf "%.2f GiB" (divf (float64 .n) 1073741824.0) -}}
{{- end -}}

{{/*
The container's CPU limit in whole cores, rounded DOWN, which is what a thread
pool can actually use. `500m` is nought whole cores and the validation below says
so rather than reading it as 500.
*/}}
{{- define "swarm-speech-server.cpuCores" -}}
{{- $c := .Values.resources.cpu | toString -}}
{{- if hasSuffix "m" $c -}}
{{- $n := trimSuffix "m" $c -}}
{{- if not (regexMatch "^[0-9]+$" $n) -}}
{{- fail (printf "resources.cpu %q: expected a whole number of cores or a millicore quantity" $c) -}}
{{- end -}}
{{- div (int64 $n) 1000 -}}
{{- else if regexMatch "^[0-9]+$" $c -}}
{{- $c -}}
{{- else -}}
{{- fail (printf "resources.cpu %q: expected a whole number of cores or a millicore quantity" $c) -}}
{{- end -}}
{{- end -}}

{{/*
Every way of deploying this chart that fails in the cluster rather than at render
time, refused here while there is still a human looking.
*/}}
{{- define "swarm-speech-server.validate" -}}
{{- $m := .Values.model -}}

{{/* The id is a URL-visible model name, a hub-cache directory and a directory
     beside the engine's working directory. The last two are why a slash, a
     leading dot or a `..` component is refused rather than escaped. */}}
{{- if not $m.id -}}
{{- fail "model.id is empty: it is the name this endpoint advertises on /v1/models, the name a client asks for, and the directory the verified weights are mounted at" -}}
{{- end -}}
{{- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9._-]*$" $m.id) -}}
{{- fail (printf "model.id %q: it travels in an OpenAI request body and becomes two directory names, so it is limited to letters, digits, dot, underscore and hyphen, starting with a letter or a digit — and in particular it carries no `/`" $m.id) -}}
{{- end -}}
{{- if contains ".." ($m.id | toString) -}}
{{- fail (printf "model.id %q contains `..`: it is used as a path component" $m.id) -}}
{{- end -}}

{{/* CTranslate2 falls back to float32 on a device that cannot execute the type
     it was asked for, so a float16 name here is not an error anywhere — it is a
     deployment three times slower than its operator believes. */}}
{{- $cpuTypes := list "int8" "int8_float32" "int16" "float32" -}}
{{- if not (has ($m.computeType | default "" | toString) $cpuTypes) -}}
{{- fail (printf "model.computeType %q is not a type CTranslate2 can execute on a CPU. The accepted types are: %s. The float16 and bfloat16 families are refused rather than accepted, because CTranslate2 silently falls back to float32 on a device that cannot run them, and `default` is refused because for this checkpoint it means float16 and therefore the same silent fallback" ($m.computeType | default "") (join ", " $cpuTypes)) -}}
{{- end -}}

{{- $cores := include "swarm-speech-server.cpuCores" . | int -}}
{{- if lt (int $m.cpuThreads) 1 -}}
{{- fail (printf "model.cpuThreads is %v: it is the number of threads one transcription may use, so it is at least 1. Zero is not `all of them` here — it hands the decision to CTranslate2's own default, which does not read the cgroup either" $m.cpuThreads) -}}
{{- end -}}
{{- if lt $cores 1 -}}
{{- fail (printf "resources.cpu is %q, which is less than one whole core: CTranslate2 runs this model on at least one thread and a sub-core limit means the cgroup throttles it to a real-time factor no transcription finishes inside" .Values.resources.cpu) -}}
{{- end -}}
{{- if gt (int $m.cpuThreads) $cores -}}
{{- fail (printf "model.cpuThreads is %d and resources.cpu is %q (%d whole cores): a pool larger than the cgroup allows does not transcribe faster, it context-switches — measured at 47-50 s for 8 threads on 8 cores against 41-44 s for 4 on 4, on the same 110 s clip. Raise resources.cpu, and the listing's resources.min with it, or lower the thread count" (int $m.cpuThreads) .Values.resources.cpu $cores) -}}
{{- end -}}

{{- $w := $m.weights | default dict -}}
{{- if not $w.repo -}}
{{- fail "model.weights.repo is empty: there is nothing to fetch the weights from" -}}
{{- end -}}
{{- if not $w.revision -}}
{{- fail "model.weights.revision is empty: a branch name is not a pin, and `main` moves. Give the commit sha the manifest was built from" -}}
{{- end -}}
{{- if not (regexMatch "^[0-9a-f]{40}$" ($w.revision | toString)) -}}
{{- fail (printf "model.weights.revision %q is not a 40-character commit sha" $w.revision) -}}
{{- end -}}
{{- if not $w.files -}}
{{- fail "model.weights.files is empty: this chart will not serve weights it cannot verify. Build a manifest with `scripts/model-weights-manifest.py --format ctranslate2`" -}}
{{- end -}}
{{- $sum := 0 -}}
{{- $names := list -}}
{{- range $i, $f := $w.files -}}
{{- if not $f.path -}}{{- fail (printf "model.weights.files[%d] has no path" $i) -}}{{- end -}}
{{- if not (regexMatch "^[0-9a-f]{64}$" (toString ($f.sha256 | default ""))) -}}
{{- fail (printf "model.weights.files[%d] (%s) has no sha256: an unverifiable file is the whole problem this manifest exists to solve" $i $f.path) -}}
{{- end -}}
{{- if not $f.size -}}{{- fail (printf "model.weights.files[%d] (%s) has no size" $i $f.path) -}}{{- end -}}
{{- $sum = add $sum (int64 $f.size) -}}
{{- $names = append $names $f.path -}}
{{- end -}}
{{- if ne (int64 $sum) (int64 ($w.totalBytes | default 0)) -}}
{{- fail (printf "model.weights.totalBytes is %d but the files add up to %d: the manifest was edited by hand" (int64 ($w.totalBytes | default 0)) (int64 $sum)) -}}
{{- end -}}

{{/* The four files faster-whisper opens, plus the model card the engine decides
     "is this a servable speech model" from. Each one missing produces a
     different and unhelpful failure at run time: no `model.bin` is a
     CTranslate2 load error in a log nobody is reading yet, and no `README.md`
     is an endpoint that starts, answers `/v1/models` with `[]` and returns 404
     for every transcription. */}}
{{- range $required := list "model.bin" "config.json" "tokenizer.json" "preprocessor_config.json" "README.md" -}}
{{- if not (has $required $names) -}}
{{- fail (printf "model.weights.files does not name %q. A CTranslate2 Whisper checkpoint is loaded from model.bin, config.json, tokenizer.json and preprocessor_config.json, and the engine only *finds* it at all by reading `library_name: ctranslate2` out of README.md — so the model card is part of the manifest here rather than documentation. Rebuild it with `scripts/model-weights-manifest.py --format ctranslate2`" $required) -}}
{{- end -}}
{{- end -}}

{{/* The volume has to hold the weights plus the `.part` file of whichever file is
     being written, and a volume that is merely nearly big enough fails after the
     download rather than before it.

     Checked for both volume shapes, not only the claim: with `persistence.enabled`
     off the same size becomes an emptyDir `sizeLimit`, and an emptyDir over its
     limit does not fail the write — the kubelet EVICTS the pod, which is a
     restart loop rather than an error message. */}}
{{- $capacity := include "swarm-speech-server.storageBytes" . | int64 -}}
{{- $needed := add (int64 $sum) (div (int64 $sum) 10) | int64 -}}
{{- if lt (int64 $capacity) (int64 $needed) -}}
{{- fail (printf "%s %s holds %d bytes but the weights need %d (%s plus a tenth for the file being written): the download would %s. Leave persistence.size empty and the chart sizes the volume from the manifest" (ternary "persistence.size" "the emptyDir sizeLimit persistence.size" .Values.persistence.enabled) (include "swarm-speech-server.persistenceSize" .) (int64 $capacity) (int64 $needed) (include "swarm-speech-server.humanBytes" (dict "n" $sum)) (ternary "fail with the volume full" "have the pod evicted" .Values.persistence.enabled)) -}}
{{- end -}}

{{/* The key, demanded whether or not there is a hostname. The engine reads it
     from a Secret through a `secretKeyRef` that is not optional, so a render
     without one does not produce an unauthenticated endpoint — it produces a pod
     the kubelet cannot start, which is a worse way to find out. */}}
{{- if not (or .Values.apiKey .Values.existingSecret) -}}
{{- if .Values.ingress.enabled -}}
{{- fail "the ingress is on and no apiKey is set: this chart does not publish an unauthenticated transcription endpoint on a public hostname, which would hand the deployment's CPU — and whatever anybody uploads to it — to whoever found the name (marketplace trap 13)" -}}
{{- else -}}
{{- fail "no apiKey is set: the engine demands one on every route and reads it from a Secret this render would not produce, so the pod would never start. A cluster-internal endpoint needs it too — a namespace is not a trust boundary once a second workload is in it. Set apiKey, or name an existingSecret" -}}
{{- end -}}
{{- end -}}

{{- if .Values.ingress.enabled -}}
{{- if not .Values.hostname -}}
{{- fail "hostname is empty and the ingress is on: there is no name to serve on" -}}
{{- end -}}
{{- if and .Values.ingress.tls.enabled (not .Values.ingress.tls.secretName) -}}
{{- fail "ingress.tls.enabled is true but ingress.tls.secretName is empty" -}}
{{- end -}}
{{- if not .Values.ingress.paths -}}
{{- fail "ingress.paths is empty and the ingress is on: the object would be created, the cloud would write its DNS, and nothing would be routed to the engine" -}}
{{- end -}}
{{- range $path := .Values.ingress.paths -}}
{{- if not (hasPrefix "/v1/" ($path | toString)) -}}
{{- fail (printf "ingress.paths carries %q: this chart publishes the two routes the listing claims — /v1/audio/transcriptions and /v1/models — and leaves the image's text-to-speech, chat-proxy, realtime and console routes inside the cluster space. A path outside /v1/ would also publish /health, which is the engine's own probe route" $path) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
