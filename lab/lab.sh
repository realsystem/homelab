#!/usr/bin/env bash
# The homelab part of the Autonomy lab (autonomy/design/lab.md, section 3.1 contract):
#   lab/lab.sh up | down | status | logs [service] | reset | verify
# Runs the real platform layers (everything except the ZFS driver and the Ansible host
# layer) in one k3s container. Needs only bash, git and docker; k3s, Flux, age and curl
# run in containers. Idempotent: `up` twice changes nothing; secrets are made once.
# Never uses sudo and never touches the host's network, firewall or systemd.
set -euo pipefail

LAB_DIR="${LAB_DIR:-$HOME/.autonomy-lab}"
LAB_NETWORK="${LAB_NETWORK:-autonomy-lab}"
LAB_PROJECT="${LAB_PROJECT:-alab}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
LAB_REPOS="${LAB_REPOS:-$(dirname "$REPO")}"
STATE="$LAB_DIR/homelab"
NODE="$LAB_PROJECT-homelab-k3s"
OCI="$LAB_PROJECT-homelab-oci"
LABELS=(--label autonomy.lab=true --label "autonomy.lab.project=$LAB_PROJECT")

K3S_IMAGE="rancher/k3s:v1.36.7-k3s1"          # same k3s as the host (k3s_version)
FLUX_IMAGE="ghcr.io/fluxcd/flux-cli:v2.10.1"  # same Flux as the host (homelab_flux_version)
OCI_IMAGE="registry:3.0.0"
TOOLS_IMAGE="alpine:3.22"
CURL_IMAGE="curlimages/curl:8.11.1"
AGNHOST="registry.k8s.io/e2e-test-images/agnhost:2.53"
BUSYBOX="busybox:1.37.0"
HURL_IMAGE="ghcr.io/orange-opensource/hurl:8.1.0"  # same as the CI conformance job
DOMAIN="lab.home.arpa"
PRIVATE_POOL="10.200.0.0/28"
CACHE_IP="10.43.200.50"

say() { printf '[homelab-lab] %s\n' "$*"; }
die() { printf '[homelab-lab] ERROR: %s\n' "$*" >&2; exit 1; }
kc() { docker exec -i "$NODE" kubectl "$@"; }
running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]; }
flux() {
  docker run --rm --network "$LAB_NETWORK" -v "$STATE/kubeconfig:/kubeconfig:ro" \
    -e KUBECONFIG=/kubeconfig "$FLUX_IMAGE" "$@"
}
ip_of() { docker inspect -f "{{(index .NetworkSettings.Networks \"$LAB_NETWORK\").IPAddress}}" "$1"; }

wait_for() {  # wait_for <seconds> <description> <command...>
  local limit="$1" what="$2"; shift 2
  local i=0
  until "$@" >/dev/null 2>&1; do
    i=$((i + 5)); [ "$i" -ge "$limit" ] && die "timed out after ${limit}s waiting for $what"
    sleep 5
  done
}

diag_gateway() {  # printed when the LAN path fails: tells an L2/ARP problem from an Envoy/TLS one
  local host="app.$HOMELAB_LAN_DOMAIN"
  say "--- diagnosis: Gateway path"
  kc get gateway,httproute -A -o wide || true
  kc -n envoy-gateway-system get svc,pods -o wide || true
  kc -n e2e-app get certificate,secret,pods -o wide || true
  kc get events -A --field-selector type=Warning --sort-by=.lastTimestamp 2>/dev/null | tail -20 || true
  kc -n metallb-system logs -l app.kubernetes.io/component=speaker --tail=30 2>/dev/null || true
  say "from the LAN (curl container), verbose:"
  docker run --rm --network "$LAB_NETWORK" -v "$HOMELAB_CA_FILE:/ca.crt:ro" "$CURL_IMAGE" -sSv --max-time 10 \
    --cacert /ca.crt --resolve "$host:443:$HOMELAB_GATEWAY_IP" "https://$host/hostname" 2>&1 | tail -25 || true
  say "from inside the cluster (skips ARP; same Envoy, same certificate):"
  kc -n default delete pod gwprobe --ignore-not-found >/dev/null 2>&1 || true
  kc -n default run gwprobe --restart=Never --image="$CURL_IMAGE" --command -- \
    curl -sSvk --max-time 10 --resolve "$host:443:$HOMELAB_GATEWAY_IP" "https://$host/hostname" >/dev/null 2>&1 || true
  kc -n default wait pod/gwprobe --for=jsonpath='{.status.phase}'=Succeeded --timeout=60s >/dev/null 2>&1 || true
  kc -n default logs gwprobe 2>&1 | tail -25 || true
  say "neighbour table of a LAN container:"
  docker run --rm --network "$LAB_NETWORK" "$BUSYBOX" sh -c \
    "ping -c1 -W2 $HOMELAB_GATEWAY_IP >/dev/null 2>&1; ip neigh" || true
}

cmd_up() {
  mkdir -p "$STATE"
  docker network inspect "$LAB_NETWORK" >/dev/null 2>&1 || docker network create "$LAB_NETWORK" >/dev/null

  # OCI registry holding the working tree for Flux.
  running "$OCI" || { docker rm -f "$OCI" >/dev/null 2>&1 || true
    docker run -d --name "$OCI" "${LABELS[@]}" --network "$LAB_NETWORK" "$OCI_IMAGE" >/dev/null; }

  # The k3s node, configured like the host (no servicelb, no Traefik).
  if ! running "$NODE"; then
    docker rm -f "$NODE" >/dev/null 2>&1 || true
    say "starting k3s ($K3S_IMAGE)"
    docker run -d --name "$NODE" "${LABELS[@]}" --privileged --network "$LAB_NETWORK" \
      --hostname "$NODE" --tmpfs /run --tmpfs /var/run \
      -v "$LAB_PROJECT-homelab-k3s-data:/var/lib/rancher/k3s" \
      "$K3S_IMAGE" server --disable=traefik --disable=servicelb --tls-san "$NODE" \
      --write-kubeconfig-mode 644 >/dev/null
  fi
  wait_for 240 "the k3s API" docker exec "$NODE" kubectl get --raw=/readyz
  wait_for 240 "the node" docker exec "$NODE" kubectl wait node --all --for=condition=Ready --timeout=5s
  docker exec "$NODE" cat /etc/rancher/k3s/k3s.yaml \
    | sed "s#https://127.0.0.1:6443#https://$NODE:6443#" > "$STATE/kubeconfig"

  # Secrets are made once and kept.
  [ -s "$STATE/age.key" ] || docker run --rm "$TOOLS_IMAGE" \
    sh -c 'apk add -q age >/dev/null && age-keygen 2>/dev/null' > "$STATE/age.key"

  say "installing Flux and pushing the working tree"
  kc get namespace flux-system >/dev/null 2>&1 || flux install >/dev/null
  local commit; commit="$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo unknown)"
  # root: flux writes its temporary tarball next to --path, and / is not writable for the image's user
  docker run --rm --user 0:0 --network "$LAB_NETWORK" -v "$REPO:/src:ro" "$FLUX_IMAGE" push artifact \
    "oci://$OCI:5000/homelab:lab" --path=/src --source=lab --revision="lab@sha1:$commit" \
    --ignore-paths=".git/,ansible/collections/" --insecure-registry >/dev/null

  # What the gitops role creates on the host, with lab values.
  local subnet prefix
  subnet="$(docker network inspect "$LAB_NETWORK" -f '{{(index .IPAM.Config 0).Subnet}}')"
  prefix="$(echo "$subnet" | cut -d. -f1-2)"
  GATEWAY_IP="$prefix.255.200"
  kc -n flux-system create secret generic sops-age --from-file=age.agekey=/dev/stdin \
    --dry-run=client -o yaml < "$STATE/age.key" | kc apply -f - >/dev/null
  # Telemetry sink (ADR 0022): what the gitops role writes on the host, with lab values. The
  # tokens are made once and kept; they protect nothing but this throwaway lab.
  [ -s "$STATE/telemetry.token" ] || head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$STATE/telemetry.token"
  [ -s "$STATE/telemetry.admin" ] || head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$STATE/telemetry.admin"
  kc create namespace telemetry --dry-run=client -o yaml | kc apply -f - >/dev/null
  kc -n telemetry create secret generic vmauth-config --dry-run=client -o yaml \
    --from-literal=admin.key="$(cat "$STATE/telemetry.admin")" \
    --from-literal=auth.yml="users:
  - bearer_token: \"$(cat "$STATE/telemetry.token")\"
    url_map:
      - src_paths: [/api/v1/write, /write, /api/v1/query, /api/v1/query_range, /api/v1/series, /api/v1/labels, '/api/v1/label/[^/]+/values', /api/v1/export, /internal/force_flush]
        url_prefix: http://victoria-metrics:8428
  - bearer_token: \"$(cat "$STATE/telemetry.token")-a\"
    url_prefix: http://victoria-metrics:8428/?extra_label=site=lab-a
  - bearer_token: \"$(cat "$STATE/telemetry.token")-b\"
    url_prefix: http://victoria-metrics:8428/?extra_label=site=lab-b
" | kc apply -f - >/dev/null
  # Stale-source alerts (ADR 0023): the host renders these from homelab_telemetry_*; the lab uses
  # a fixed rule (the expression itself is covered by tests/alerts) with no wait before firing.
  kc -n telemetry create secret generic vmalert-rules --dry-run=client -o yaml \
    --from-literal=rules.yml='groups:
  - name: telemetry-sources
    interval: 15s
    rules:
      - alert: SourceStopped
        expr: (time() - max by (site,node,source) (tlast_over_time({__name__!~"ALERTS|ALERTS_FOR_STATE",site!="",source!=""}[7d]))) > 1h
        for: 0s
        labels: {severity: warning}
' | kc apply -f - >/dev/null
  kc -n telemetry create secret generic alertmanager-config --dry-run=client -o yaml \
    --from-literal=alertmanager.yml='route: {receiver: none}
receivers: [{name: none}]
' | kc apply -f - >/dev/null
  [ -s "$STATE/grafana.password" ] || head -c 12 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$STATE/grafana.password"
  kc -n telemetry create secret generic grafana-admin --dry-run=client -o yaml \
    --from-literal=password="$(cat "$STATE/grafana.password")" | kc apply -f - >/dev/null
  kc -n flux-system create secret generic ntfy-address --from-literal=address=http://127.0.0.1:9/lab \
    --dry-run=client -o yaml | kc apply -f - >/dev/null
  kc -n flux-system create configmap homelab-vars --dry-run=client -o yaml \
    --from-literal=HOMELAB_POOL_FAST=fast --from-literal=HOMELAB_POOL_BULK=bulk \
    --from-literal=HOMELAB_EXPOSURE=wireguard --from-literal=HOMELAB_PRIVATE_POOL="$PRIVATE_POOL" \
    --from-literal=HOMELAB_LAN=https --from-literal=HOMELAB_GATEWAY=enabled \
    --from-literal=HOMELAB_CERT_MANAGER=enabled --from-literal=HOMELAB_ALERTS=enabled \
    --from-literal=HOMELAB_LAN_DOMAIN="$DOMAIN" --from-literal=HOMELAB_LAN_POOL="$prefix.255.200-$prefix.255.210" \
    --from-literal=HOMELAB_LAN_GATEWAY_IP="$GATEWAY_IP" \
    --from-literal=HOMELAB_TELEMETRY=wireguard --from-literal=HOMELAB_TELEMETRY_CLASS=local-path \
    --from-literal=HOMELAB_TELEMETRY_SIZE=2Gi --from-literal=HOMELAB_TELEMETRY_RETENTION=1y --from-literal=HOMELAB_TELEMETRY_ALERTS=enabled --from-literal=HOMELAB_TELEMETRY_GRAFANA=https \
    --from-literal=HOMELAB_REGISTRY_CACHE=enabled --from-literal=HOMELAB_REGISTRY_CACHE_IP="$CACHE_IP" \
    --from-literal=HOMELAB_REGISTRY_CACHE_CLASS=local-path --from-literal=HOMELAB_REGISTRY_CACHE_SIZE=2Gi \
    | kc apply -f - >/dev/null
  kc apply -f - >/dev/null <<EOF
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata: {name: homelab, namespace: flux-system}
spec:
  interval: 1m
  url: oci://$(ip_of "$OCI"):5000/homelab
  ref: {tag: lab}
  insecure: true
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata: {name: homelab, namespace: flux-system}
spec:
  interval: 10m
  retryInterval: 30s
  timeout: 25m
  path: ./tests/e2e/cluster
  prune: true
  wait: true
  sourceRef: {kind: OCIRepository, name: homelab}
  decryption: {provider: sops, secretRef: {name: sops-age}}
  postBuild:
    substituteFrom: [{kind: ConfigMap, name: homelab-vars}]
EOF
  flux reconcile source oci homelab -n flux-system >/dev/null 2>&1 || true

  say "waiting for every platform layer (up to 25 min on a cold start)"
  kc -n flux-system wait kustomization/homelab --for=condition=Ready --timeout=25m >/dev/null

  # Point containerd at the registry cache only now that it is Ready (as the gitops role does).
  if ! docker exec "$NODE" test -f /etc/rancher/k3s/registries.yaml; then
    say "switching containerd to the registry cache (restarts k3s once)"
    printf 'mirrors:\n  docker.io:\n    endpoint: ["http://%s:5000"]\n' "$CACHE_IP" \
      | docker exec -i "$NODE" sh -c 'cat > /etc/rancher/k3s/registries.yaml'
    docker restart "$NODE" >/dev/null
    wait_for 240 "k3s after the restart" docker exec "$NODE" kubectl get --raw=/readyz
    wait_for 240 "the node after the restart" docker exec "$NODE" kubectl wait node --all --for=condition=Ready --timeout=5s
    # Pods restart with the node; wait for the LAN data path to come back before declaring the lab up.
    wait_for 300 "the Gateway data plane after the restart" docker exec "$NODE" \
      kubectl wait deploy --all -n envoy-gateway-system --for=condition=Available --timeout=5s
    wait_for 300 "MetalLB after the restart" docker exec "$NODE" \
      kubectl -n metallb-system rollout status ds/metallb-speaker --timeout=5s
  fi

  kc -n cert-manager get secret homelab-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > "$STATE/ca.crt"
  cat > "$LAB_DIR/homelab.env" <<EOF
HOMELAB_KUBECONFIG=$STATE/kubeconfig
HOMELAB_GATEWAY_IP=$GATEWAY_IP
HOMELAB_LAN_DOMAIN=$DOMAIN
HOMELAB_CA_FILE=$STATE/ca.crt
EOF
  say "up: gateway https://*.$DOMAIN at $GATEWAY_IP on network $LAB_NETWORK; settings in $LAB_DIR/homelab.env"
}

check() { say "check: $1"; }

cmd_verify() {
  running "$NODE" || die "the lab is not up: run lab/lab.sh up"
  # shellcheck source=/dev/null
  . "$LAB_DIR/homelab.env"
  local work="/tmp/homelab-verify"
  docker exec "$NODE" rm -rf "$work"
  docker exec "$NODE" mkdir -p "$work"
  docker cp "$REPO/tests" "$NODE:$work/tests"
  docker cp "$REPO/platform" "$NODE:$work/platform"

  check "test app and agent namespaces deploy"
  kc apply -k "$work/tests/e2e/app" >/dev/null
  kc apply -k "$work/tests/e2e/agent" >/dev/null
  kc -n e2e-app rollout status deploy/app --timeout=180s >/dev/null

  check "Gateway holds its fixed LAN address"
  wait_for 150 "the Gateway address" sh -c \
    "[ \"\$(docker exec $NODE kubectl -n envoy-gateway-system get gateway lan -o jsonpath='{.status.addresses[0].value}')\" = $HOMELAB_GATEWAY_IP ]"

  check "HTTPS through the Gateway, trusted by the internal CA"
  local curl=(docker run --rm --network "$LAB_NETWORK" -v "$HOMELAB_CA_FILE:/ca.crt:ro" "$CURL_IMAGE")
  local i=0
  until "${curl[@]}" -sf --max-time 10 --cacert /ca.crt \
    --resolve "app.$HOMELAB_LAN_DOMAIN:443:$HOMELAB_GATEWAY_IP" "https://app.$HOMELAB_LAN_DOMAIN/hostname" >/dev/null 2>&1; do
    i=$((i + 15)); [ "$i" -ge 180 ] && { diag_gateway; die "no HTTPS answer from the test app after 180s"; }
    sleep 5
  done

  check "plain HTTP redirects to HTTPS"
  [ "$("${curl[@]}" -s -o /dev/null -w '%{http_code}' --resolve "app.$HOMELAB_LAN_DOMAIN:80:$HOMELAB_GATEWAY_IP" \
    "http://app.$HOMELAB_LAN_DOMAIN/")" = "301" ] || die "HTTP did not redirect"

  check "private Service got an address from the WireGuard pool (not the .0 address)"
  wait_for 120 "a private address" sh -c \
    "docker exec $NODE kubectl -n e2e-app get svc app-private -o jsonpath='{.status.loadBalancer.ingress[0].ip}' | grep -qE '^10\.200\.0\.([1-9]|1[0-4])$'"

  check "network policy blocks other namespaces"
  kc create namespace e2e-outside --dry-run=client -o yaml | kc apply -f - >/dev/null
  kc -n e2e-outside delete pod probe --ignore-not-found >/dev/null
  kc -n e2e-outside run probe --restart=Never --image="$AGNHOST" --command -- \
    /agnhost connect app.e2e-app.svc.cluster.local:8080 --timeout=5s >/dev/null
  kc -n e2e-outside wait pod/probe --for=jsonpath='{.status.phase}'=Failed --timeout=90s >/dev/null

  check "egress allowlist: DNS works, other egress is blocked"
  kc -n e2e-agent delete pod dns probe --ignore-not-found >/dev/null
  kc -n e2e-agent run dns --restart=Never --image="$BUSYBOX" --command -- \
    nslookup kubernetes.default.svc.cluster.local >/dev/null
  kc -n e2e-agent wait pod/dns --for=jsonpath='{.status.phase}'=Succeeded --timeout=90s >/dev/null
  kc -n e2e-agent run probe --restart=Never --image="$AGNHOST" --command -- \
    /agnhost connect app.e2e-app.svc.cluster.local:8080 --timeout=5s >/dev/null
  kc -n e2e-agent wait pod/probe --for=jsonpath='{.status.phase}'=Failed --timeout=90s >/dev/null

  check "registry cache serves Docker Hub pulls"
  docker exec "$NODE" crictl pull "docker.io/library/$BUSYBOX" >/dev/null
  kc -n registry-cache delete pod catalog --ignore-not-found >/dev/null
  kc -n registry-cache run catalog --restart=Never --image="$CURL_IMAGE" --command -- \
    curl -sf "http://$CACHE_IP:5000/v2/_catalog" >/dev/null
  kc -n registry-cache wait pod/catalog --for=jsonpath='{.status.phase}'=Succeeded --timeout=120s >/dev/null
  kc -n registry-cache logs catalog | grep -q 'library/busybox' || die "busybox did not go through the cache"

  check "telemetry: the ingest Service holds a private-pool address, not a LAN one (TI-004)"
  wait_for 120 "the ingest address" sh -c \
    "docker exec $NODE kubectl -n telemetry get svc ingest -o jsonpath='{.status.loadBalancer.ingress[0].ip}' | grep -qE '^10\.200\.0\.([1-9]|1[0-4])$'"
  kc -n telemetry rollout status deploy/victoria-metrics --timeout=180s >/dev/null
  kc -n telemetry rollout status deploy/vmauth --timeout=180s >/dev/null

  check "telemetry: the conformance suite passes against the in-cluster sink (TI-002, 011, 012, 030, 031)"
  local now t1 t2 t3 token admin
  now=$(date +%s); t1=$(( (now - 43200) * 1000 )); t2=$(( t1 + 1000 )); t3=$(( t1 + 2000 ))
  token="$(cat "$STATE/telemetry.token")"; admin="$(cat "$STATE/telemetry.admin")"
  kc -n telemetry delete job conformance --ignore-not-found >/dev/null
  kc -n telemetry delete configmap conformance --ignore-not-found >/dev/null
  kc -n telemetry create configmap conformance --from-file="$work/tests/conformance/ingest" >/dev/null
  kc -n telemetry apply -f - >/dev/null <<EOF
apiVersion: batch/v1
kind: Job
metadata: {name: conformance}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: hurl
          image: $HURL_IMAGE
          args: [--test, --variable, "base_url=http://ingest:8427", --variable, "token=$token",
                 --variable, "t1_ms=$t1", --variable, "t3_ms=$t3",
                 --variable, "t1_ns=${t1}000000", --variable, "t2_ns=${t2}000000", --variable, "t3_ns=${t3}000000",
                 /t/auth.hurl, /t/backfill.hurl]
          securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}, seccompProfile: {type: RuntimeDefault}}
          volumeMounts: [{name: t, mountPath: /t}]
      volumes: [{name: t, configMap: {name: conformance}}]
EOF
  kc -n telemetry wait job/conformance --for=condition=complete --timeout=240s >/dev/null \
    || { kc -n telemetry logs job/conformance || true; die "the conformance suite failed against the sink"; }

  check "telemetry: admin and delete paths are not routed; vmauth's own endpoints need the admin key"
  kc -n telemetry delete pod routes --ignore-not-found >/dev/null
  kc -n telemetry run routes --restart=Never --image="$CURL_IMAGE" --command -- sh -c "
    code() { curl -g -s -o /dev/null -w '%{http_code}' \"\$@\"; }
    [ \"\$(code -X POST -H 'Authorization: Bearer $token' 'http://ingest:8427/api/v1/admin/tsdb/delete_series?match[]=up')\" = 400 ] &&
    [ \"\$(code -H 'Authorization: Bearer $token' http://ingest:8427/snapshot/create)\" = 400 ] &&
    [ \"\$(code http://ingest:8427/metrics)\" = 401 ] && [ \"\$(code http://ingest:8427/debug/pprof/)\" = 401 ] &&
    [ \"\$(code 'http://ingest:8427/metrics?authKey=$admin')\" = 200 ]" >/dev/null
  kc -n telemetry wait pod/routes --for=jsonpath='{.status.phase}'=Succeeded --timeout=90s >/dev/null \
    || { kc -n telemetry logs routes || true; die "an admin path is reachable through the ingest port"; }

  check "telemetry: the ingest Service has no NodePort (it would be open on the LAN)"
  [ -z "$(kc -n telemetry get svc ingest -o jsonpath='{.spec.ports[*].nodePort}')" ] || die "ingest has a NodePort"

  check "telemetry: a site's token cannot read another site or write in its name (TI-007)"
  kc -n telemetry delete pod isolation --ignore-not-found >/dev/null
  kc -n telemetry run isolation --restart=Never --image="$CURL_IMAGE" --command -- sh -c "
    set -e; u=http://ingest:8427
    curl -sf -H 'Authorization: Bearer $token-b' \$u/write --data-binary 'iso,site=lab-b,node=n,source=s value=2'
    curl -sf -H 'Authorization: Bearer $token-a' \$u/write --data-binary 'iso,site=lab-b,node=spoof,source=s value=1'
    curl -sf -X POST -H 'Authorization: Bearer $token' \$u/internal/force_flush; sleep 2
    get() { curl -g -sf -H \"Authorization: Bearer \$1\" \"\$u/api/v1/export?match[]=iso_value\$2\"; }
    hidden() { if grep -q \"\$1\"; then echo \"leaked: \$1\"; exit 1; fi; }
    get $token-a '' > /tmp/a; get $token-a '&extra_label=site=lab-b' > /tmp/a2; get $token-b '' > /tmp/b
    grep -q lab-a /tmp/a; grep -q lab-b /tmp/b
    hidden lab-b < /tmp/a; hidden lab-b < /tmp/a2; hidden spoof < /tmp/b" >/dev/null
  kc -n telemetry wait pod/isolation --for=jsonpath='{.status.phase}'=Succeeded --timeout=120s >/dev/null \
    || { kc -n telemetry logs isolation || true; die "site tokens are not isolated"; }

  check "telemetry: data survives a restart of the TSDB"
  # Not "rollout restart": it edits the Deployment, and Flux reverting that restarts the store again
  # at a random moment during the later checks.
  kc -n telemetry delete pod -l app=victoria-metrics --wait=true >/dev/null
  kc -n telemetry rollout status deploy/victoria-metrics --timeout=180s >/dev/null
  kc -n telemetry delete pod persist --ignore-not-found >/dev/null
  kc -n telemetry run persist --restart=Never --image="$CURL_IMAGE" --command -- sh -c "
    curl -g -sf --retry 10 --retry-all-errors --retry-delay 3 -H 'Authorization: Bearer $token' \
      'http://ingest:8427/api/v1/export?match[]=conformance_backfill_value' | grep -q '\"values\":\[1,2,3\]'" >/dev/null
  kc -n telemetry wait pod/persist --for=jsonpath='{.status.phase}'=Succeeded --timeout=120s >/dev/null \
    || { kc -n telemetry logs persist || true; die "data did not survive the restart"; }

  check "telemetry: a source that stopped reporting raises SourceStopped; a live one does not (TI-040)"
  kc -n telemetry rollout status deploy/vmalert --timeout=180s >/dev/null
  kc -n telemetry rollout status deploy/alertmanager --timeout=180s >/dev/null
  kc -n telemetry delete pod stale --ignore-not-found >/dev/null
  kc -n telemetry run stale --restart=Never --image="$CURL_IMAGE" --command -- sh -c "
    old=\$(( (\$(date +%s) - 7200) * 1000000000 )); new=\$(( \$(date +%s) * 1000000000 ))
    curl -sf -X POST -H 'Authorization: Bearer $token' http://ingest:8427/write \
      --data-binary \"stale_probe,site=lab-stale,node=n1,source=probe value=1 \$old
stale_probe,site=lab-live,node=n1,source=probe value=1 \$new\" &&
    curl -sf -X POST -H 'Authorization: Bearer $token' http://ingest:8427/internal/force_flush &&
    i=0; until curl -sf http://vmalert:8880/api/v1/alerts | grep -q 'lab-stale'; do
      i=\$((i+1)); [ \$i -gt 30 ] && { echo 'no alert for the stale source'; exit 1; }; sleep 5; done
    curl -sf http://vmalert:8880/api/v1/alerts | grep -q 'lab-live' && { echo 'alert for a live source'; exit 1; }
    i=0; until curl -sf http://alertmanager:9093/api/v2/alerts | grep -q 'lab-stale'; do
      i=\$((i+1)); [ \$i -gt 30 ] && { echo 'Alertmanager did not get the alert'; exit 1; }; sleep 5; done" >/dev/null
  kc -n telemetry wait pod/stale --for=jsonpath='{.status.phase}'=Succeeded --timeout=360s >/dev/null \
    || { kc -n telemetry logs stale || true; die "stale-source alerting did not work"; }

  check "telemetry: Grafana is up, reads the store, has the provisioned dashboard and is served through the Gateway (ADR 0024)"
  kc -n telemetry rollout status deploy/grafana --timeout=240s >/dev/null
  local gpw; gpw="$(cat "$STATE/grafana.password")"
  kc -n telemetry delete pod grafana-check --ignore-not-found >/dev/null
  kc -n telemetry run grafana-check --restart=Never --image="$CURL_IMAGE" --command -- sh -c "
    set -e
    curl -sf --retry 10 --retry-all-errors --retry-delay 3 http://grafana:3000/api/health | grep -q '\"database\": *\"ok\"'
    curl -sf --retry 10 --retry-all-errors --retry-delay 3 -u admin:$gpw http://grafana:3000/api/datasources/uid/victoriametrics/health | grep -q OK
    curl -sf -u admin:$gpw 'http://grafana:3000/api/search?query=Source%20health' | grep -q source-health
    curl -sf -u admin:$gpw http://grafana:3000/api/dashboards/uid/source-health | grep -q 'interval'
    [ \"\$(curl -s -o /dev/null -w '%{http_code}' http://grafana:3000/api/dashboards/uid/source-health)\" = 401 ]" >/dev/null
  kc -n telemetry wait pod/grafana-check --for=jsonpath='{.status.phase}'=Succeeded --timeout=240s >/dev/null \
    || { kc -n telemetry logs grafana-check || true; die "Grafana did not come up healthy"; }
  [ "$("${curl[@]}" -s -o /dev/null -w '%{http_code}' --cacert /ca.crt --resolve "grafana.$HOMELAB_LAN_DOMAIN:443:$HOMELAB_GATEWAY_IP" \
    "https://grafana.$HOMELAB_LAN_DOMAIN/login")" = 200 ] || die "Grafana is not served through the Gateway"

  check "telemetry: turning the layer off keeps the data, turning it on again finds it (ADR 0026)"
  local volume; volume="$(kc -n telemetry get pvc victoria-metrics -o jsonpath='{.spec.volumeName}')"
  kc -n flux-system patch configmap homelab-vars --type=merge -p '{"data":{"HOMELAB_TELEMETRY":"disabled"}}' >/dev/null
  flux reconcile kustomization homelab -n flux-system --timeout=5m >/dev/null 2>&1 || true
  wait_for 300 "the sink to be removed" sh -c "! docker exec $NODE kubectl -n telemetry get deploy victoria-metrics"
  [ "$(kc -n telemetry get pvc victoria-metrics -o jsonpath='{.spec.volumeName}{.metadata.deletionTimestamp}')" = "$volume" ] \
    || die "turning telemetry off removed its volume"
  kc -n flux-system patch configmap homelab-vars --type=merge -p '{"data":{"HOMELAB_TELEMETRY":"wireguard"}}' >/dev/null
  flux reconcile kustomization homelab -n flux-system --timeout=5m >/dev/null 2>&1 || true
  wait_for 300 "the sink to come back" docker exec "$NODE" kubectl -n telemetry get deploy victoria-metrics vmauth
  kc -n telemetry rollout status deploy/victoria-metrics --timeout=180s >/dev/null
  kc -n telemetry rollout status deploy/vmauth --timeout=180s >/dev/null
  kc -n telemetry delete pod persist --ignore-not-found >/dev/null
  kc -n telemetry run persist --restart=Never --image="$CURL_IMAGE" --command -- sh -c "
    curl -g -sf --retry 10 --retry-all-errors --retry-delay 3 -H 'Authorization: Bearer $token' \
      'http://ingest:8427/api/v1/export?match[]=conformance_backfill_value' | grep -q '\"values\":\[1,2,3\]'" >/dev/null
  kc -n telemetry wait pod/persist --for=jsonpath='{.status.phase}'=Succeeded --timeout=120s >/dev/null \
    || { kc -n telemetry logs persist || true; die "the data is gone after turning telemetry off and on"; }

  check "priority classes exist"
  kc get priorityclass homelab-platform homelab-ingest homelab-batch >/dev/null
  say "verify: all checks passed"
}

cmd_down() {
  docker ps -aq --filter label=autonomy.lab=true --filter "label=autonomy.lab.project=$LAB_PROJECT" \
    --filter "name=$LAB_PROJECT-homelab-" | xargs -r docker rm -f >/dev/null
  say "down (state kept in $STATE; reset removes it)"
}

cmd_reset() {
  cmd_down
  docker volume rm "$LAB_PROJECT-homelab-k3s-data" >/dev/null 2>&1 || true
  rm -rf "$STATE" "$LAB_DIR/homelab.env"
  say "reset"
}

cmd_status() {
  docker ps --filter "name=$LAB_PROJECT-homelab-" --format 'table {{.Names}}\t{{.Status}}'
  running "$NODE" || return 0
  kc -n flux-system get kustomizations,helmreleases -A 2>/dev/null || true
  kc get pods -A -o wide 2>/dev/null || true
}

cmd_logs() {
  local svc="${1:-}"
  case "$svc" in
    "" | k3s) docker logs --tail 200 "$NODE" ;;
    flux) for c in source-controller kustomize-controller helm-controller; do
            kc -n flux-system logs "deploy/$c" --tail 80 || true; done ;;
    *) kc logs -A -l "app.kubernetes.io/name=$svc" --tail 200 ;;
  esac
}

case "${1:-}" in
  up) cmd_up ;;
  down) cmd_down ;;
  status) cmd_status ;;
  logs) shift; cmd_logs "${1:-}" ;;
  reset) cmd_reset ;;
  verify) cmd_verify ;;
  *) echo "usage: $0 up | down | status | logs [k3s|flux|<app name>] | reset | verify" >&2; exit 2 ;;
esac
: "$LAB_REPOS"  # part of the contract; this part needs no sibling checkouts
