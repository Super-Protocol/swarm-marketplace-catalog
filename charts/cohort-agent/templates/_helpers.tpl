{{/*
Names. One Pod, one Service, one Ingress, two Secrets and a ConfigMap, all named
from the release so a render says which deployment it belongs to and nothing
more.
*/}}
{{- define "cohort-agent.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "cohort-agent.fullname" -}}
{{- if contains .Chart.Name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name (include "cohort-agent.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "cohort-agent.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{ include "cohort-agent.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "cohort-agent.selectorLabels" -}}
app.kubernetes.io/name: {{ include "cohort-agent.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/*
The pack, parsed once. Only ever used to read `policies` out of it: `pack.json`
itself is written from the original string, because the officer's signature
covers the trust section and nothing here is allowed to be the reason a byte of
it moved.
*/}}
{{- define "cohort-agent.pack" -}}
{{- fromJson (required "organizationPack is required: a node does not start without the signed pack" .Values.organizationPack) | toJson -}}
{{- end -}}

{{/*
An image reference. A digest wins over a tag, because a digest is what the
listing declares and what the cloud resolves (ADR-007 item 4); a render with
neither is a mistake worth failing on rather than a `:latest` nobody declared.
*/}}
{{- define "cohort-agent.image" -}}
{{- $image := .image -}}
{{- if $image.digest -}}
{{- printf "%s@%s" $image.repository $image.digest -}}
{{- else if $image.tag -}}
{{- printf "%s:%s" $image.repository $image.tag -}}
{{- else -}}
{{- fail (printf "images.%s needs a digest or a tag" .key) -}}
{{- end -}}
{{- end -}}

{{- define "cohort-agent.packSecretName" -}}
{{- printf "%s-pack" (include "cohort-agent.fullname" .) -}}
{{- end -}}

{{- define "cohort-agent.policySecretName" -}}
{{- printf "%s-policies" (include "cohort-agent.fullname" .) -}}
{{- end -}}

{{- define "cohort-agent.guardrailsSecretName" -}}
{{- printf "%s-guardrails" (include "cohort-agent.fullname" .) -}}
{{- end -}}

{{/*
The applied state's claim (ADR-010 §3.1).

One object, named from the release like everything else, and **the same object in
every deployment** — which is what keeps it out of the per-organization
difference: the claim, its name and its mount are in the Pod spec and so in the
evidence digest; its contents are not.
*/}}
{{- define "cohort-agent.stateClaimName" -}}
{{- printf "%s-state" (include "cohort-agent.fullname" .) -}}
{{- end -}}

{{- define "cohort-agent.publicConfigName" -}}
{{- printf "%s-public" (include "cohort-agent.fullname" .) -}}
{{- end -}}

{{- define "cohort-agent.pullSecretName" -}}
{{- if .Values.imagePullSecret.name -}}
{{- .Values.imagePullSecret.name -}}
{{- else -}}
{{- printf "%s-pull" (include "cohort-agent.fullname" .) -}}
{{- end -}}
{{- end -}}

{{/*
The same security context for all four containers. Nothing here writes to its own
filesystem: the receipts and the applied state go to the state claim and
everything else is read-only by design.
*/}}
{{- define "cohort-agent.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop:
    - ALL
{{- end -}}
