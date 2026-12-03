#!/bin/bash
# Lint and render the chart with every ci/*-values.yaml and validate the output against the Kubernetes schemas.
# Usage: scripts/check.sh
set -euo pipefail
cd "$(dirname "$0")/.."
chart=charts/nuwa-app
rm -rf out && mkdir -p out

echo "== release: every chart's version has a CHANGELOG entry (the tag is pushed after merge from that entry)"
for chart_dir in charts/*/; do
  name=$(sed -n 's/^name: *//p' "${chart_dir}Chart.yaml")
  version=$(sed -n 's/^version: *//p' "${chart_dir}Chart.yaml")
  grep -qx "## $name $version" CHANGELOG.md ||
    { echo "$name $version: no '## $name $version' heading in CHANGELOG.md (add it, then tag $name-$version after merge)" >&2; exit 1; }
done

for values in "$chart"/ci/*-values.yaml; do
  case_name="$(basename "$values" -values.yaml)"
  echo "== $case_name"
  helm lint --strict "$chart" -f "$values" --quiet
  helm template "$case_name" "$chart" -n test -f "$values" >"out/$case_name.yaml"
  kubeconform -strict -summary -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    "out/$case_name.yaml"
done

for case_name in placeholder retired; do
  echo "== $case_name renders nothing that runs the image"
  if grep -nE '^kind: (Deployment|Job|CronJob|ScaledObject)$' "out/$case_name.yaml"; then
    echo "$case_name rendered a workload" >&2
    exit 1
  fi
done
echo "== pods carry no chart version (a chart bump alone mustn't restart every app)"
# once on the Deployment's own labels, never in its pod template
count=$(helm template full "$chart" -n test -f "$chart/ci/full-values.yaml" --show-only templates/deployment.yaml \
  | grep -c 'helm.sh/chart' || true)
if [ "$count" != 1 ]; then
  echo "helm.sh/chart appears $count times in the Deployment, expected 1 (its own labels only)" >&2
  exit 1
fi

echo "== egress none: the static case's policy refuses every outgoing connection"
policy=$(helm template static "$chart" -n test -f "$chart/ci/static-values.yaml" --show-only templates/networkpolicy.yaml)
if ! grep -qx '  policyTypes: \[Ingress, Egress\]' <<<"$policy" || ! grep -qx '  egress: \[\]' <<<"$policy"; then
  echo "static case: expected policyTypes [Ingress, Egress] with egress []" >&2
  exit 1
fi

echo "== closed by default: the minimal case gets a policy - only the node in, nothing out"
policy=$(helm template minimal "$chart" -n test -f "$chart/ci/minimal-values.yaml" --show-only templates/networkpolicy.yaml)
for want in '  policyTypes: \[Ingress, Egress\]' '  egress: \[\]' '            cidr: 10.42.0.1/32'; do
  grep -qx "$want" <<<"$policy" || { echo "minimal case: missing '$want'" >&2; exit 1; }
done
if grep -q '172.16.0.0/12' <<<"$policy"; then
  echo "minimal case: Docker's range is no longer a default host address" >&2
  exit 1
fi
echo "== egress allow and enabled false stay possible"
policy=$(helm template allow "$chart" -n test -f "$chart/ci/egress-allow-values.yaml" --show-only templates/networkpolicy.yaml)
grep -qx '  policyTypes: \[Ingress\]' <<<"$policy" || { echo "egress-allow case: expected Ingress only" >&2; exit 1; }
if grep -q '^kind: NetworkPolicy$' "out/no-policy.yaml"; then
  echo "no-policy case: rendered a NetworkPolicy" >&2
  exit 1
fi

echo "== egress internet: DNS to CoreDNS, then public addresses only"
policy=$(helm template internet "$chart" -n test -f "$chart/ci/internet-values.yaml" --show-only templates/networkpolicy.yaml)
for want in '  policyTypes: \[Ingress, Egress\]' '              k8s-app: kube-dns' '            cidr: 0.0.0.0/0' \
  '            except: \[10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16, 127.0.0.0/8\]'; do
  if ! grep -qx "$want" <<<"$policy"; then
    echo "internet case: missing line: $want" >&2
    exit 1
  fi
done

echo "== runtimeClassName: set only when asked"
gpu=$(helm template gpu "$chart" -n test -f "$chart/ci/gpu-values.yaml" --show-only templates/deployment.yaml)
if ! grep -qx '      runtimeClassName: nvidia' <<<"$gpu"; then
  echo "gpu case: missing runtimeClassName: nvidia" >&2
  exit 1
fi
if helm template minimal "$chart" -n test -f "$chart/ci/minimal-values.yaml" | grep -q runtimeClassName; then
  echo "minimal case: runtimeClassName rendered without being set" >&2
  exit 1
fi

echo "== toNamespaces: egress to the named apps + DNS, and nothing more"
to=$(helm template to "$chart" -n test -f "$chart/ci/to-namespaces-values.yaml" --show-only templates/networkpolicy.yaml)
grep -q 'values: \["felt-llm"\]' <<<"$to" || { echo "toNamespaces case: no rule to felt-llm" >&2; exit 1; }
grep -q 'k8s-app: kube-dns' <<<"$to" || { echo "toNamespaces case: no DNS rule" >&2; exit 1; }
echo "== heartbeat.port: probes on the health port, the Service still on the app's"
dep=$(helm template to "$chart" -n test -f "$chart/ci/to-namespaces-values.yaml" --show-only templates/deployment.yaml)
[ "$(grep -c 'port: health' <<<"$dep")" = 3 ] || { echo "heartbeat.port: not every probe uses the health port" >&2; exit 1; }
grep -q 'containerPort: 8001' <<<"$dep" || { echo "heartbeat.port: no health container port" >&2; exit 1; }
if helm template to "$chart" -n test -f "$chart/ci/to-namespaces-values.yaml" --show-only templates/service.yaml | grep -q '8001\|health'; then
  echo "heartbeat.port: the health port leaked into the Service" >&2; exit 1
fi
eg=$(sed -n '/^  egress:/,/^  ingress:/p' <<<"$to")
grep -q 'cidr: 192.168.10.110/32' <<<"$eg" || { echo "toAddresses case: no rule to the address" >&2; exit 1; }
grep -q '{ protocol: TCP, port: 443 }' <<<"$eg" || { echo "toAddresses case: the address rule has no port" >&2; exit 1; }
if grep 'cidr:' <<<"$eg" | grep -qv '192.168.10.110/32'; then echo "toNamespaces case (egress none): an ipBlock beyond toAddresses" >&2; exit 1; fi
none=$(helm template none "$chart" -n test -f "$chart/ci/static-values.yaml" --show-only templates/networkpolicy.yaml 2>/dev/null || true)
if [ -n "$none" ] && ! grep -q 'egress: \[\]' <<<"$none"; then
  echo "static case: egress none no longer renders egress: []" >&2
  exit 1
fi

echo "== nodePorts: only the -ports Service is a NodePort, UDP kept; TCP probes; grace period"
game=out/game.yaml
[ "$(grep -c '^  type: NodePort$' "$game")" = 1 ] || { echo "game: the app's own Service must stay ClusterIP" >&2; exit 1; }
grep -q '^  name: game-ports$' "$game" || { echo "game: no game-ports Service" >&2; exit 1; }
[ "$(grep -c 'protocol: UDP' "$game")" = 2 ] || { echo "game: UDP lost (Service port + container port)" >&2; exit 1; }
[ "$(grep -c 'tcpSocket:' "$game")" = 3 ] || { echo "game: scheme TCP must give three tcpSocket probes" >&2; exit 1; }
grep -q 'terminationGracePeriodSeconds: 120' "$game" || { echo "game: grace period missing" >&2; exit 1; }
if grep -q terminationGracePeriodSeconds out/full.yaml; then echo "full: grace period set without asking" >&2; exit 1; fi

echo "== sidecars: native (initContainers, restartPolicy Always), restricted like the app; supplementalGroups; EXEC probes"
side=$(sed -n '/^kind: Deployment$/,/^---$/p' out/sidecar.yaml)
init=$(sed -n '/^      initContainers:$/,/^      containers:$/p' <<<"$side")
[ "$(grep -c '^        - name: ' <<<"$init")" = 2 ] || { echo "sidecar: expected 2 init containers" >&2; exit 1; }
[ "$(grep -c '^          restartPolicy: Always$' <<<"$init")" = 2 ] || { echo "sidecar: a sidecar without restartPolicy Always" >&2; exit 1; }
for want in '            allowPrivilegeEscalation: false' '            readOnlyRootFilesystem: true' '              drop: \[ALL\]'; do
  [ "$(grep -cx "$want" <<<"$init")" = 2 ] || { echo "sidecar: not every sidecar has: $want" >&2; exit 1; }
done
grep -qx '          image: zot.clockmost.com/meru/printer@sha256:a\{64\}' <<<"$init" || { echo "sidecar: no default to the app image" >&2; exit 1; }
grep -qx '              clockmost.com/ender: 1' <<<"$init" || { echo "sidecar: the device's extended resource is lost" >&2; exit 1; }
grep -qx '        supplementalGroups: \[986\]' <<<"$side" || { echo "sidecar: supplementalGroups missing" >&2; exit 1; }
app=$(sed -n '/^      containers:$/,$p' <<<"$side")
[ "$(grep -c '^            exec:$' <<<"$app")" = 3 ] || { echo "sidecar: heartbeat EXEC must give three exec probes" >&2; exit 1; }
if grep -q 'httpGet:' <<<"$app"; then echo "sidecar: an httpGet probe beside EXEC" >&2; exit 1; fi
if grep -qE 'initContainers|supplementalGroups' out/full.yaml; then echo "full: sidecars/supplementalGroups set without asking" >&2; exit 1; fi

echo "== toAddresses: TCP by default, UDP when asked, every protocol (ICMP too) without ports"
eg=$(sed -n '/^  egress:/,/^  ingress:/p' out/lan-monitor.yaml)
for want in '            cidr: 192.168.10.0/24' '        - { protocol: TCP, port: 10050 }' '        - { protocol: TCP, port: 6443 }' \
  '            cidr: 192.168.10.1/32' '        - { protocol: UDP, port: 161 }' '            cidr: 192.168.10.110/32'; do
  grep -qx -- "$want" <<<"$eg" || { echo "lan-monitor: missing line: $want" >&2; exit 1; }
done
[ "$(grep -c '^      ports:$' <<<"$eg")" = 3 ] || { echo "lan-monitor: expected ports on DNS + the two ported entries only" >&2; exit 1; }
last=$(sed -n '/cidr: 192.168.10.110\/32/,$p' <<<"$eg")
if grep -q 'ports:' <<<"$last"; then echo "lan-monitor: the ports-less entry has ports" >&2; exit 1; fi

echo "== service links: off on every pod unless asked"
for f in out/*.yaml; do
  pods=$(grep -cE '^ *containers:$' "$f" || true)
  off=$(grep -cE '^ *enableServiceLinks: false$' "$f" || true)
  on=$(grep -cE '^ *enableServiceLinks: true$' "$f" || true)
  [ "$((off + on))" = "$pods" ] || { echo "$f: $pods pod specs but $((off + on)) enableServiceLinks" >&2; exit 1; }
  if [ "$f" = out/lan-monitor.yaml ]; then want_on=$pods; else want_on=0; fi
  [ "$on" = "$want_on" ] || { echo "$f: enableServiceLinks true $on times, expected $want_on" >&2; exit 1; }
done

echo "== servicePorts: on the app's own Service and container, which stays ClusterIP"
svc=$(helm template minimal "$chart" -n test -f "$chart/ci/minimal-values.yaml" \
  --set 'servicePorts[0].name=metrics' --set 'servicePorts[0].port=9300' --show-only templates/service.yaml)
if grep -q 'NodePort' <<<"$svc" || ! grep -q 'targetPort: metrics' <<<"$svc"; then
  echo "servicePorts: expected a ClusterIP Service with a metrics port" >&2
  exit 1
fi

echo "== reloadsSecrets: Reloader skips the Deployment"
dep=$(helm template minimal "$chart" -n test -f "$chart/ci/minimal-values.yaml" --set reloadsSecrets=true \
  --show-only templates/deployment.yaml)
if ! grep -q 'reloader.stakater.com/auto: "false"' <<<"$dep"; then
  echo "reloadsSecrets: expected reloader.stakater.com/auto: \"false\" on the Deployment" >&2
  exit 1
fi
if helm template minimal "$chart" -n test -f "$chart/ci/minimal-values.yaml" --show-only templates/deployment.yaml |
  grep -q 'reloader.stakater.com/auto'; then
  echo "reloadsSecrets off: the Deployment must not opt out of Reloader" >&2
  exit 1
fi

echo "== MERU_IMAGE_TAG: the image tag, the app container only"
dep=$(helm template full "$chart" -n test -f "$chart/ci/full-values.yaml" --show-only templates/deployment.yaml)
[ "$(grep -c 'name: MERU_IMAGE_TAG' <<<"$dep")" = 1 ] ||
  { echo "full: MERU_IMAGE_TAG must appear exactly once (the app container only)" >&2; exit 1; }
grep -A1 'name: MERU_IMAGE_TAG' <<<"$dep" | grep -q 'value: "3f2c1ab"' ||
  { echo "full: MERU_IMAGE_TAG is not the image tag" >&2; exit 1; }
job=$(helm template job "$chart" -n test -f "$chart/ci/job-values.yaml" --show-only templates/cronjob.yaml)
grep -A1 'name: MERU_IMAGE_TAG' <<<"$job" | grep -q 'value: ""' ||
  { echo "job: MERU_IMAGE_TAG missing (empty is still set when the file names no tag)" >&2; exit 1; }

# meru-baseline: the network policies Meru puts in every app namespace.
baseline=charts/meru-baseline
for values in "$baseline"/ci/*-values.yaml; do
  case_name="baseline-$(basename "$values" -values.yaml)"
  echo "== $case_name"
  helm lint --strict "$baseline" -f "$values" --quiet
  helm template "$case_name" "$baseline" -n test -f "$values" >"out/$case_name.yaml"
  kubeconform -strict -summary -schema-location default "out/$case_name.yaml"
done
echo "== baseline: every pod closed both ways, the database open only on 5432 and its status port, out to the backup store"
policy=$(helm template b "$baseline" -n test --show-only templates/networkpolicies.yaml)
for want in '  name: meru-default-deny' '  podSelector: {}' '  policyTypes: \[Ingress, Egress\]' \
  '      - { key: cnpg.io/cluster, operator: Exists }' '        - { protocol: TCP, port: 5432 }' \
  '        - { protocol: TCP, port: 8000 }' '      app.kubernetes.io/component: migrate' \
  '              kubernetes.io/metadata.name: garage' '        - { protocol: TCP, port: 3900 }'; do
  grep -qx "$want" <<<"$policy" || { echo "baseline: missing '$want'" >&2; exit 1; }
done
front=$(sed -n '/name: meru-front-door/,/^---/p' <<<"$policy")
for want in '      - { key: cnpg.io/cluster, operator: DoesNotExist }' '              kubernetes.io/metadata.name: caddy'; do
  grep -qx "$want" <<<"$front" || { echo "baseline: meru-front-door missing '$want'" >&2; exit 1; }
done
out=$(sed -n '/name: meru-front-door-out/,/^---/p' <<<"$policy")
for want in '  policyTypes: \[Egress\]' '      - { key: cnpg.io/cluster, operator: DoesNotExist }' \
  '              kubernetes.io/metadata.name: caddy' '        - { protocol: TCP, port: 443 }'; do
  grep -qx "$want" <<<"$out" || { echo "baseline: meru-front-door-out missing '$want'" >&2; exit 1; }
done
if helm template b "$baseline" -n test --set frontDoorNamespace= | grep -q 'meru-front-door'; then
  echo "baseline: frontDoorNamespace empty, but meru-front-door rendered" >&2
  exit 1
fi
if sed -n '/name: meru-database/,/^---/p' <<<"$policy" | sed -n '/ingress:/,/ports:/p' | grep -q 'namespaceSelector:'; then
  echo "baseline: no databaseClients set, but the database lets another namespace in" >&2
  exit 1
fi
