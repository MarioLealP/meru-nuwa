# Changelog

## [Unreleased]

### Fixed
- Renovate preset: the nuwa-base copier template is no longer digest-pinned (`pinDigests: false` on the copier rule).
  The pin never stuck (copier's `_commit` keeps the tag), so every run re-proposed it, found the merged pin PR of the
  same title and skipped the branch - the v0.3.1 bump with it, in every repo without an open template PR.
- `values.yaml` comments for `extraPorts` and `nodePorts` said NodePort traffic arrives from the node's address. The
  NetworkPolicy sees the client's address, firewalld does not gate NodePorts, and an `extraPorts` Service gives its HTTP
  port a random NodePort too. Comments only; no chart version change.

## meru-baseline 0.4.0

### Added
- `meru-front-door-out`: every pod of the app except its Postgres may reach the front door's namespace on 443. Once the
  Caddy pods own the node's 443, kube-proxy rewrites node:443 to the Caddy pod before the policy looks, so the apps'
  `toAddresses: <node>/32 [443]` stops matching (tested on Alexander 2026-12-03); naming the namespace does.

## meru-baseline 0.3.0

### Added
- `meru-front-door`: the Caddy pods' namespace (`frontDoorNamespace`, default `caddy`, Meru/caddy) may reach every pod
  of the app except its Postgres. Caddy moves from the host into k3s; until now it reached apps from the node's address,
  which nuwa-app's policy already lets in. Set `frontDoorNamespace: ""` to render no rule.

## nuwa-app 0.34.0

### Added
- `MERU_IMAGE_TAG` in the app container's environment: the image tag, the release tag (a commit's first 12 characters)
  that meru-release writes to `deploy/values.yaml` on every release. An app reports its running version from this
  instead of a build-time stamp, which the key-free build never knew. The app container only - sidecars may run
  another image, and a migrate Job never reports a version.

## nuwa-app 0.33.0

### Added
- `persistence[].storageClass: bulk` - the 1 TB data HDD (`/srv/data/k8s/<namespace>/<volume>/`, LUKS, in the backup
  tier): big, slow-is-fine data that must be kept, like Nextcloud's files. Databases stay on `local`.

## meru-baseline 0.2.0

### Added
- `meru-database` lets the Postgres pods out to the backup store (`backupStore`, default Meru/garage's S3 API on
  3900), so CNPG's Barman Cloud plugin can archive WAL and take base backups under the default deny.

## nuwa-app 0.32.0

### Changed (breaking for apps that relied on the defaults)
- `networkPolicy.enabled` defaults to `true` and `networkPolicy.egress` to `none`: every app gets a NetworkPolicy,
  closed both ways - only the node gets in, nothing goes out (not even DNS) until the app lists `toNamespaces` /
  `toAddresses`, or says `egress: internet`. `egress: allow` and `enabled: false` still work, as explicit choices.
- `networkPolicy.hostAddresses` defaults to `[10.42.0.1/32]` (the node). Docker's `172.16.0.0/12` is gone: Caddy and
  Gitea run on the host since 2026-11-14 and reach pods from the node's address.

Moving an app to 0.32.0: if its values don't set `networkPolicy.enabled` and `networkPolicy.egress`, write down what
it calls first (or set `egress: allow` to keep today's behaviour). Apps that set both render as in 0.31.0, except for
the default `hostAddresses`.

## nuwa-app 0.31.0

### Changed
- `reloadsSecrets: true` also sets `reloader.stakater.com/auto: "false"` on the Deployment: Meru dropped Kyverno
  (2026-11-15) and Reloader now does the restart on a Secret change. An app on an older chart that sets
  `reloadsSecrets` is skipped by namespace in Meru/meru's `platform/reloader.yaml` until it moves to 0.31.0+.

### Removed
- `scripts/check.sh` no longer takes a Kyverno policies dir.

Apps that don't set `reloadsSecrets` render byte-for-byte as in 0.30.0.

## nuwa-app 0.30.0

### Added
- `servicePorts`: more ports on the app's own Service, inside the cluster only (it stays ClusterIP), each also a named
  container port on the app - e.g. Authentik's metrics on 9300 for the host's Zabbix agent at the fixed clusterIP.
  `extraPorts` would have made the Service a NodePort.

Apps that don't set it render byte-for-byte as in 0.29.0.

## nuwa-app 0.29.0

### Added
- `networkPolicy.toAddresses[].protocol`: `TCP` (default, as before), `UDP` or `SCTP`, for every port of that entry -
  e.g. `{cidr: 192.168.10.1/32, protocol: UDP, ports: [161]}` for a router's SNMP. Needs `ports`.
- `networkPolicy.toAddresses[].ports` is optional: an entry without it allows every port and protocol to that range,
  ICMP (ping) included - NetworkPolicy has no ICMP protocol, and a rule with no ports allows them all (k3s's policy
  controller, kube-router, enforces it that way too). For Zabbix pinging LAN hosts.
- `serviceLinks`: turns Kubernetes' service-link env vars back on for an app that wants them (default `false`).

### Changed
- Every pod the chart renders (Deployment, CronJob, migrate Job) now sets `enableServiceLinks: false`: no more
  `<SERVICE>_PORT=tcp://...` style env vars for the namespace's Services. Meru apps find each other by DNS, and the vars
  can collide with app settings - Immich crash-looped on `IMMICH_PORT` (2026-11-13). An app that read one of those vars
  must set `serviceLinks: true` or use DNS. The pod template changes, so each app's pods restart once on moving to
  0.29.0.

Apart from `enableServiceLinks: false` on each pod, apps that set none of these render byte-for-byte as in 0.28.0
(all 41 Meru apps checked).

## nuwa-app 0.28.0

### Added
- `sidecars`: native sidecars (init containers with `restartPolicy: Always`) - more containers in the app's pod that
  start before it and run beside it, e.g. Klipper next to Moonraker over a unix socket on the shared data volume. Each
  has a name, its own resources (rule 5), and optionally an image (default: the app's), command, args, env, secretEnv,
  ports, volumeMounts (of the pod's own volumes) and raw probes. Every sidecar gets the app's restricted container
  securityContext, not overridable.
- `supplementalGroups`: extra groups for the pod (e.g. the group owning a device a device plugin hands in).
- `heartbeat.scheme: EXEC` with `heartbeat.exec`: the three probes run a command in the app container.

### Changed
- `resources` (the app's and a sidecar's) accepts extended resources (`<domain>/<name>: <integer>`, e.g.
  `clockmost.com/ender: 1` from a device plugin); the schema refused them before.

Apps that set none of these render byte-for-byte as in 0.27.0 (all 36 Meru apps checked).

## nuwa-app 0.27.0

### Added
- `heartbeat.scheme: TCP`: the probes only open a TCP connection (on the health port, else the app's port) - for an
  app with no HTTP at all, like a game server.
- `nodePorts`: ports on the node, TCP or UDP, in a Service of their own (`<name>-ports`), so the app's own Service stays
  ClusterIP and its other ports (a game's RCON) never reach the node. `targetPort: true` points one at the app's main
  port; otherwise a container port named after the entry is added. `extraPorts` stays as it is (Warpgate's SSH).
- `terminationGracePeriodSeconds`: time after SIGTERM before the kill (0 = Kubernetes' 30) - e.g. saving a world.

Apps that set none of these render byte-for-byte as in 0.26.0 (all 33 Meru apps checked).

## nuwa-app 0.26.0

### Added
- `heartbeat.port`: the probes use this separate container port (named `health`) instead of the app's port - for an
  app whose own port demands client certificates, which the kubelet never presents (drive-rag on Meru's mTLS, D127).
  Not added to the Service. Apps that don't set it render byte-for-byte as in 0.25.0.

## nuwa-app 0.25.0

### Added
- `networkPolicy.toAddresses`: with `egress: none` or `internet`, the app's pods may also reach these address ranges
  on the listed TCP ports only - e.g. `{cidr: 192.168.10.110/32, ports: [443]}` for Caddy on the host (Authentik's
  keys and tokens), a private address `internet` leaves out. Apps that don't set it render byte-for-byte as in 0.24.0.

## nuwa-app 0.24.0

### Added
- `networkPolicy.toNamespaces`: with `egress: none` or `internet`, the app's pods may also open connections to the
  pods of the named apps (their namespaces), plus DNS through CoreDNS - e.g. `[felt-llm]` for poe2rag. The other app's
  own policy must let this one in (`fromNamespaces`). Apps that don't set it render byte-for-byte as in 0.23.0.

## nuwa-app 0.23.0

### Added
- `runtimeClassName`: the pods' RuntimeClass, e.g. `nvidia` with env `NVIDIA_VISIBLE_DEVICES: all` for Felt's GPU
  services, which share both cards (a device plugin would give each pod whole cards). Apps that don't set it render
  byte-for-byte as in 0.22.0.

## nuwa-app 0.22.0

### Added
- `networkPolicy.egress`: `internet` lets the app's pods reach DNS (CoreDNS only) and public addresses - never the
  LAN, the cluster, Docker's compose networks, the node or link-local. For an app that only talks to the internet
  (SearXNG, the Twitch miners). Apps that don't set it render byte-for-byte as in 0.21.0.

## nuwa-app 0.21.0

### Added
- `networkPolicy.egress`: `none` lets the app's pods open no connections at all (not even DNS), for an app that only
  answers - the nuwa-static template's sites. Default `allow`; apps that don't set it render byte-for-byte as in 0.20.0.

## nuwa-app 0.20.0

### Added
- `glitchtip.dsn`: the app's GlitchTip DSN (D125), written by Shikigami at onboarding. Set, the pod gets `SENTRY_DSN`
  for the Sentry SDK. Apps that don't set it render byte-for-byte as in 0.19.0.

## nuwa-app 0.19.0

### Added
- `certificate.keyEncoding`: `PKCS8` writes the certificate's private key in PKCS#8, for a server that only reads that format
  (granian, which serves GlitchTip). Apps that don't set it render byte-for-byte as in 0.18.0.

## nuwa-app 0.18.0

### Added
- `heartbeat.host`: the Host header the probes send. For an app that refuses requests to other hosts, like GlitchTip
  (Django's `ALLOWED_HOSTS`), whose probes would otherwise get 400 for the pod's IP. Apps that don't set it render
  byte-for-byte as in 0.17.0.

## nuwa-app 0.17.0

### Added
- `reloadsSecrets`: for an app that picks up new secret files itself, so a rotated Secret doesn't restart it.

## nuwa-app 0.16.0

### Added
- `externalSecrets.<name>.mountPath`: the Secret as read-only files, for an app that can't read secrets from the environment.
- `externalSecrets.<name>.files`: the Secret's keys as templates, so a config file stays in git with only its secret in
  OpenBao. For Warpgate, whose config file is its only way to get the OIDC client secret.

## nuwa-app 0.15.0

### Added
- `extraPorts`: ports that aren't HTTP, published on the node (`name`, `port`, `nodePort`). Any entry makes the Service a
  NodePort. For Warpgate's SSH, which Caddy can't forward.
- `heartbeat.scheme`: `HTTPS` for an app that only serves TLS. Apps that set neither render byte-for-byte as in 0.14.0.

## nuwa-app 0.14.0

### Added
- `job`: a scheduled app instead of a long-running one (D107). `job.schedule` set (cron, `timeZone` default
  Europe/Lisbon) renders a CronJob in place of the Deployment and the Service: one pod per run, never overlapping
  (`concurrencyPolicy: Forbid`), `backoffLimit` retries, stopped after `activeDeadlineSeconds`, finished runs kept a
  week. The pod spec is the Deployment's (now shared, `nuwa-app.podSpec`) minus port and probes - Kyverno's probe
  rule covers long-running workloads only. Zabbix watches the CronJob's `status.lastSuccessfulTime`. Not with
  `autoscaling` (the chart fails). Deployments render byte-for-byte as in 0.13.0.

## nuwa-app 0.13.0

### Added
- `authentikLogin`: the app's own Authentik login without an app password (D104). Mounts a service-account token meant
  for Authentik only (audience `authentik`, 1 hour, renewed by the kubelet) read-only at `mountPath`; the app sends it
  as its client_credentials assertion. It opens only what a protected Authentik blueprint grants the app's
  `<namespace>/<service account>`. Off by default.

## nuwa-app 0.10.0

### Added
- `kubernetesApi`: the app's own Kubernetes API token, for an app that reads the cluster itself (Shikigami reads Argo
  CD Applications, D85). Mounts a service-account token for the API server (10 minutes, renewed by the kubelet) and
  the cluster CA (`kube-root-ca.crt`) read-only at `mountPath`; `automountServiceAccountToken` stays false. It can do
  only what RBAC grants the app's service account (Meru/meru `rbac/`). Off by default.

## nuwa-app 0.9.0

### Added
- `enabled` (default true): false = the app is retired (D84) - the Deployment, migration Job and ScaledObject stop
  rendering, so the pods go on the next sync; Service, volumes, secrets etc. stay until Charon purges the namespace.
  Shikigami sets it in the app's last commit before archiving the repo. The same gate as the placeholder digest.

### Changed
- The pod template's labels are the selector pair + the CMDB labels rule 7 asks of pods (`part-of`, `owner`) - no
  `helm.sh/chart` / `managed-by`. A chart bump alone no longer changes the pod template, so it no longer restarts
  every app (seen on Echo's 0.7.0 -> 0.8.0). Moving to 0.9.0 itself restarts each app once (the labels change).

## nuwa-app 0.8.0

### Changed
- Until CI's first build - the digest still the template's all-zero placeholder - the Deployment, the migration Job
  and the ScaledObject aren't rendered; the rest of the app (Service, volumes, secrets, ...) is. Before, Kyverno
  refused the unsigned placeholder pod and Argo CD kept retrying that revision (up to ~1 h of backoff) before it took
  the build's digest commit - hit on Echo's first template-built deploy. A real digest renders as before.

## nuwa-app 0.7.0

### Added
- `openbaoLogin`: the app's own OpenBao login, for an app that writes to OpenBao itself (Shikigami, D79). Mounts a
  service-account token meant for OpenBao only (audience `openbao`, 10 minutes, renewed by the kubelet) and OpenBao's
  CA (`<name>-openbao-ca` ConfigMap) read-only at `mountPath`. The token opens nothing until OpenBao's admin binds a
  role to the app's service account. Off by default; everyone else keeps reading through `externalSecrets`.

## nuwa-app 0.6.0

### Added
- `clusterIP`: a fixed Service address from the static band (10.43.0.2-10.43.0.255), for callers outside the
  cluster that can't resolve its DNS name - first user: Gitea's webhook to Shikigami. Empty (default) = Kubernetes
  picks, as before.

## nuwa-app 0.5.0

### Added
- `autoscaling`: KEDA scales the app on its own backlog (D75). A `ScaledObject` polls `GET <path>` on the app's
  Service from inside the cluster (KEDA's metrics-api trigger, no credentials) and keeps one replica per
  `targetValue` waiting items between `minReplicas` and `maxReplicas`. While it's on, the Deployment leaves
  `replicas` out so Argo CD and KEDA's HPA don't fight over it. Off by default; stateless apps only.

## nuwa-app 0.4.0

### Added
- `certificate`: a TLS certificate for the app's in-cluster names (`<name>.<namespace>.svc` and
  `.svc.cluster.local`), issued by OpenBao's `pki_meru` through cert-manager and renewed before it expires (24h,
  renewed 8h before by default). Mounted read-only at `/var/run/meru/tls` (`tls.crt`, `tls.key`, `ca.crt`), for
  mTLS as server and client. With it come the `certs` ServiceAccount, the permission for cert-manager to request
  its token, and the `openbao` Issuer (role `meru-certs`).

### Changed
- ESO logs in through the shared role `meru-eso` instead of `meru-<namespace>-eso`: OpenBao fills in the namespace
  from the login, so a new app needs no OpenBao setup of its own.
- The `eso` ServiceAccount and the SecretStore moved to sync-wave -2, a wave before the ExternalSecrets: in the same
  wave the store wasn't ready for the first try.

## nuwa-app 0.3.0

### Added
- `externalSecrets`: Secrets the External Secrets Operator fills from OpenBao (`apps/meru/<namespace>/eso/<name>`,
  every key), owned by their ExternalSecret. With it come the `eso` ServiceAccount (ESO's login, role
  `meru-<namespace>-eso`) and the `openbao` SecretStore, all in sync-wave -1 so the Deployment waits for them.
  `openbao.refreshInterval` (default 5m) is how often ESO re-reads.
- The chart refuses a `migrate.secretEnv` that names one of them: the PreSync migration runs before the Sync phase
  creates it, so a first install would wait forever.

## nuwa-app 0.2.1

### Fixed
- The migration Job no longer names the app's ServiceAccount: on a first install its PreSync hook ran before that
  account existed, and every pod was refused.

## nuwa-app 0.2.0

### Added
- `secretEnv` (and `migrate.secretEnv`): settings from Kubernetes Secrets, `{NAME: {secret, key}}`.
- `heartbeat.readyPath`: readiness on its own path (an app's "can serve" check); defaults to `heartbeat.path`.
- `migrate`: a Job from the app's image that Argo CD runs as a PreSync hook before every rollout - a failure stops
  the sync and the old version keeps serving. Its pod is labelled `<name>-migrate`, so the Service never selects it.

## nuwa-app 0.1.0

### Added
- `nuwa-app` 0.1.0: Deployment, Service, ServiceAccount and optional PersistentVolumeClaims for one web app,
  compliant with Meru's admission rules by construction; values schema; `scripts/check.sh`.
