{{/* Selector labels - fixed for the app's lifetime. */}}
{{- define "nuwa-app.selectorLabels" -}}
app.kubernetes.io/name: {{ .Values.name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* Every resource carries these: the selector pair plus Meru's CMDB labels (owner, part-of), which Thoth and Rancher read. */}}
{{- define "nuwa-app.labels" -}}
{{ include "nuwa-app.selectorLabels" . }}
app.kubernetes.io/part-of: {{ .Values.partOf }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
meru.clockmost.com/owner: {{ .Values.owner }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{/* A pod's labels: the selector pair plus the CMDB labels - no chart version, so a chart bump
alone never changes the pod template (and never restarts every app). */}}
{{- define "nuwa-app.podLabels" -}}
{{ include "nuwa-app.selectorLabels" . }}
app.kubernetes.io/part-of: {{ .Values.partOf }}
meru.clockmost.com/owner: {{ .Values.owner }}
{{- end }}

{{/* repository[:tag]@digest - the digest decides what runs, the tag is for people. */}}
{{- define "nuwa-app.image" -}}
{{ include "nuwa-app.imageRef" .Values.image }}
{{- end }}

{{/* The same for any {repository, digest, tag} - a sidecar's own image. */}}
{{- define "nuwa-app.imageRef" -}}
{{ .repository }}{{ with .tag }}:{{ . }}{{ end }}@{{ .digest }}
{{- end }}

{{/* Whether the workload (Deployment, migration Job, ScaledObject) renders. Not until CI's first build - the digest is
the template's all-zero placeholder, which can't be pulled, and Argo CD would keep retrying that revision
instead of taking the build's digest commit - and not once the app is retired (`enabled: false`, Shikigami's last
commit before it archives the repo; the pods stop on the next sync). Everything else (Service, volumes, secrets, ...)
renders either way, until Charon purges the namespace. */}}
{{- define "nuwa-app.runs" -}}
{{- if and .Values.enabled (ne .Values.image.digest "sha256:0000000000000000000000000000000000000000000000000000000000000000") }}true{{ end }}
{{- end }}

{{/* env entries from Secrets: {NAME: {secret, key}} -> valueFrom.secretKeyRef. */}}
{{- define "nuwa-app.secretEnv" -}}
{{- range $name, $ref := . }}
- name: {{ $name }}
  valueFrom:
    secretKeyRef:
      name: {{ $ref.secret }}
      key: {{ $ref.key }}
{{- end }}
{{- end }}

{{/* The migration Job's labels: the CMDB labels, but its own name, so no app selector ever matches it. */}}
{{- define "nuwa-app.migrateLabels" -}}
app.kubernetes.io/name: {{ .Values.name }}-migrate
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: migrate
app.kubernetes.io/part-of: {{ .Values.partOf }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
meru.clockmost.com/owner: {{ .Values.owner }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{/* The pod spec the Deployment and the CronJob share (job.schedule set = a CronJob: no port, no probes - a job
runs to its end, so only long-running workloads get probes). Everything else is the same for both. */}}
{{- /* What a probe does: an HTTP GET on the heartbeat path, or with heartbeat.scheme TCP only a TCP connect (for an app
with no HTTP at all, e.g. a game server). On the health port when heartbeat.port is set, else on the app's port. With
heartbeat.scheme EXEC a command in the app container (heartbeat.exec), for an app whose health has no port at all. */}}
{{- define "nuwa-app.probeAction" -}}
{{- $v := .root.Values -}}
{{- if eq $v.heartbeat.scheme "EXEC" -}}
exec:
  command:
    {{- toYaml $v.heartbeat.exec | nindent 4 }}
{{- else if eq $v.heartbeat.scheme "TCP" -}}
tcpSocket:
  port: {{ if $v.heartbeat.port }}health{{ else }}http{{ end }}
{{- else -}}
httpGet:
  path: {{ .path }}
  port: {{ if $v.heartbeat.port }}health{{ else }}http{{ end }}
  {{- if eq $v.heartbeat.scheme "HTTPS" }}
  scheme: HTTPS
  {{- end }}
  {{- with $v.heartbeat.host }}
  httpHeaders:
    - name: Host
      value: {{ . | quote }}
  {{- end }}
{{- end }}
{{- end }}

{{- define "nuwa-app.podSpec" -}}
serviceAccountName: {{ .Values.name }}
automountServiceAccountToken: false
enableServiceLinks: {{ .Values.serviceLinks }}
{{- with .Values.terminationGracePeriodSeconds }}
terminationGracePeriodSeconds: {{ . }}
{{- end }}
{{- with .Values.runtimeClassName }}
runtimeClassName: {{ . }}
{{- end }}
# Pod Security "restricted", spelled out so the pod passes it whatever the image does.
securityContext:
  runAsNonRoot: true
  runAsUser: {{ .Values.runAsUser }}
  runAsGroup: {{ .Values.runAsUser }}
  fsGroup: {{ .Values.runAsUser }}
  {{- with .Values.supplementalGroups }}
  supplementalGroups: [{{ join ", " . }}]
  {{- end }}
  seccompProfile:
    type: RuntimeDefault
{{- with .Values.sidecars }}
# Native sidecars: init containers that keep running (restartPolicy Always) beside the app, started before it and
# stopped after it. Same restricted securityContext as the app; their volumeMounts name the pod's own volumes.
initContainers:
  {{- range . }}
  - name: {{ .name }}
    image: {{ if .image }}{{ include "nuwa-app.imageRef" .image }}{{ else }}{{ include "nuwa-app.image" $ }}{{ end }}
    restartPolicy: Always
    {{- with .command }}
    command:
      {{- toYaml . | nindent 6 }}
    {{- end }}
    {{- with .args }}
    args:
      {{- toYaml . | nindent 6 }}
    {{- end }}
    {{- with .ports }}
    ports:
      {{- range . }}
      - name: {{ .name }}
        containerPort: {{ .port }}
      {{- end }}
    {{- end }}
    {{- if or .env .secretEnv }}
    env:
      {{- range $key, $value := .env }}
      - name: {{ $key }}
        value: {{ $value | quote }}
      {{- end }}
      {{- with .secretEnv }}
      {{- include "nuwa-app.secretEnv" . | trim | nindent 6 }}
      {{- end }}
    {{- end }}
    {{- with .startupProbe }}
    startupProbe:
      {{- toYaml . | nindent 6 }}
    {{- end }}
    {{- with .livenessProbe }}
    livenessProbe:
      {{- toYaml . | nindent 6 }}
    {{- end }}
    {{- with .readinessProbe }}
    readinessProbe:
      {{- toYaml . | nindent 6 }}
    {{- end }}
    resources:
      {{- toYaml .resources | nindent 6 }}
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities:
        drop: [ALL]
    {{- with .volumeMounts }}
    volumeMounts:
      {{- toYaml . | nindent 6 }}
    {{- end }}
  {{- end }}
{{- end }}
containers:
  - name: app
    image: {{ include "nuwa-app.image" . }}
    {{- with .Values.command }}
    command:
      {{- toYaml . | nindent 6 }}
    {{- end }}
    {{- with .Values.args }}
    args:
      {{- toYaml . | nindent 6 }}
    {{- end }}
{{- if not .Values.job.schedule }}
    ports:
      - name: http
        containerPort: {{ .Values.port }}
      {{- with .Values.heartbeat.port }}
      - name: health
        containerPort: {{ . }}
      {{- end }}
      {{- range .Values.extraPorts }}
      - name: {{ .name }}
        containerPort: {{ .port }}
      {{- end }}
      {{- range .Values.servicePorts }}
      - name: {{ .name }}
        containerPort: {{ .port }}
      {{- end }}
      {{- range .Values.nodePorts }}
      {{- if not .targetPort }}
      - name: {{ .name }}
        containerPort: {{ .port }}
        {{- if eq (.protocol | default "TCP") "UDP" }}
        protocol: UDP
        {{- end }}
      {{- end }}
      {{- end }}
{{- end }}
    env:
      - name: PORT
        value: {{ .Values.port | quote }}
      # The running version: the image tag, which is the release tag (a commit's first 12 characters). meru-release
      # rewrites image.tag on every release, so this env is the one version source that can't go stale - an app
      # reports it instead of stamping a build file (the build never knows the tag). The app container only:
      # sidecars may run another image, and a migrate Job never reports a version.
      - name: MERU_IMAGE_TAG
        value: {{ .Values.image.tag | quote }}
      {{- if .Values.otel.enabled }}
      - name: OTEL_SERVICE_NAME
        value: {{ .Values.name }}
      - name: OTEL_RESOURCE_ATTRIBUTES
        value: service.namespace={{ .Release.Namespace }},meru.owner={{ .Values.owner }}
      {{- with .Values.otel.endpoint }}
      - name: OTEL_EXPORTER_OTLP_ENDPOINT
        value: {{ . | quote }}
      {{- end }}
      {{- end }}
      {{- with .Values.glitchtip.dsn }}
      - name: SENTRY_DSN
        value: {{ . | quote }}
      {{- end }}
      {{- range $key, $value := .Values.env }}
      - name: {{ $key }}
        value: {{ $value | quote }}
      {{- end }}
      {{- include "nuwa-app.secretEnv" .Values.secretEnv | nindent 6 }}
{{- if not .Values.job.schedule }}
    # Rule 6: the platform knows when the app is up (startup), alive (liveness) and serving (readiness).
    startupProbe:
      {{- include "nuwa-app.probeAction" (dict "root" $ "path" $.Values.heartbeat.path) | nindent 6 }}
      periodSeconds: 2
      timeoutSeconds: {{ .Values.heartbeat.timeoutSeconds }}
      failureThreshold: {{ .Values.heartbeat.startupFailureThreshold }}
    livenessProbe:
      {{- include "nuwa-app.probeAction" (dict "root" $ "path" $.Values.heartbeat.path) | nindent 6 }}
      periodSeconds: {{ .Values.heartbeat.periodSeconds }}
      timeoutSeconds: {{ .Values.heartbeat.timeoutSeconds }}
      failureThreshold: {{ .Values.heartbeat.failureThreshold }}
    readinessProbe:
      {{- include "nuwa-app.probeAction" (dict "root" $ "path" ($.Values.heartbeat.readyPath | default $.Values.heartbeat.path)) | nindent 6 }}
      periodSeconds: {{ .Values.heartbeat.periodSeconds }}
      timeoutSeconds: {{ .Values.heartbeat.timeoutSeconds }}
      failureThreshold: 1
{{- end }}
    # Rule 5.
    resources:
      {{- toYaml .Values.resources | nindent 6 }}
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities:
        drop: [ALL]
    {{- if or .Values.tmp.enabled .Values.persistence .Values.configMaps .Values.certificate.enabled .Values.openbaoLogin.enabled .Values.kubernetesApi.enabled (include "nuwa-app.mountedSecrets" .) }}
    volumeMounts:
      {{- if .Values.tmp.enabled }}
      - name: tmp
        mountPath: /tmp
      {{- end }}
      {{- range .Values.persistence }}
      - name: {{ .name }}
        mountPath: {{ .mountPath }}
      {{- end }}
      {{- range .Values.configMaps }}
      - name: cm-{{ .name }}
        mountPath: {{ .mountPath }}
        readOnly: true
      {{- end }}
      {{- range $name, $secret := .Values.externalSecrets }}
      {{- with $secret.mountPath }}
      - name: es-{{ $name | replace "." "-" }}
        mountPath: {{ . }}
        readOnly: true
      {{- end }}
      {{- end }}
      {{- if .Values.certificate.enabled }}
      - name: tls
        mountPath: {{ .Values.certificate.mountPath }}
        readOnly: true
      {{- end }}
      {{- if .Values.openbaoLogin.enabled }}
      - name: openbao
        mountPath: {{ .Values.openbaoLogin.mountPath }}
        readOnly: true
      {{- end }}
      {{- if .Values.kubernetesApi.enabled }}
      - name: kubernetes-api
        mountPath: {{ .Values.kubernetesApi.mountPath }}
        readOnly: true
      {{- end }}
      {{- if .Values.authentikLogin.enabled }}
      - name: authentik
        mountPath: {{ .Values.authentikLogin.mountPath }}
        readOnly: true
      {{- end }}
    {{- end }}
{{- if or .Values.tmp.enabled .Values.persistence .Values.configMaps .Values.certificate.enabled .Values.openbaoLogin.enabled .Values.kubernetesApi.enabled .Values.authentikLogin.enabled (include "nuwa-app.mountedSecrets" .) }}
volumes:
  {{- if .Values.tmp.enabled }}
  - name: tmp
    emptyDir:
      sizeLimit: {{ .Values.tmp.sizeLimit }}
  {{- end }}
  {{- range .Values.persistence }}
  - name: {{ .name }}
    persistentVolumeClaim:
      claimName: {{ $.Values.name }}-{{ .name }}
  {{- end }}
  {{- range .Values.configMaps }}
  - name: cm-{{ .name }}
    configMap:
      name: {{ .name }}
      optional: true # made outside the chart; the pod starts before the first one exists
  {{- end }}
  {{- range $name, $secret := .Values.externalSecrets }}
  {{- if $secret.mountPath }}
  - name: es-{{ $name | replace "." "-" }}
    secret:
      secretName: {{ $name }}
      defaultMode: 0400
  {{- end }}
  {{- end }}
  {{- if .Values.certificate.enabled }}
  - name: tls
    secret:
      secretName: {{ .Values.name }}-tls
      defaultMode: 0400
  {{- end }}
  {{- if .Values.openbaoLogin.enabled }}
  - name: openbao
    projected:
      defaultMode: 0400
      sources:
        - serviceAccountToken:
            audience: openbao
            expirationSeconds: 600
            path: token
        - configMap:
            name: {{ .Values.name }}-openbao-ca
            items:
              - key: ca.crt
                path: ca.crt
  {{- end }}
  {{- if .Values.authentikLogin.enabled }}
  - name: authentik
    projected:
      defaultMode: 0400
      sources:
        - serviceAccountToken:
            audience: authentik
            expirationSeconds: 3600
            path: token
  {{- end }}
  {{- if .Values.kubernetesApi.enabled }}
  - name: kubernetes-api
    projected:
      defaultMode: 0400
      sources:
        - serviceAccountToken: # no audience: the API server's own
            expirationSeconds: 600
            path: token
        - configMap:
            name: kube-root-ca.crt # every namespace has it
            items:
              - key: ca.crt
                path: ca.crt
  {{- end }}
{{- end }}
{{- end }}

{{/* Non-empty when some externalSecrets entry is mounted as files. */}}
{{- define "nuwa-app.mountedSecrets" -}}
{{- range $name, $secret := .Values.externalSecrets }}{{ if $secret.mountPath }}{{ $name }} {{ end }}{{ end }}
{{- end }}
