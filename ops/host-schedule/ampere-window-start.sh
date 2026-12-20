#!/usr/bin/env bash
set -euo pipefail

export LIBVIRT_DEFAULT_URI=qemu:///system
export LC_ALL=C

lock_file="/run/ampere-window.lock"
window_flag="/run/ampere-auto-window-ready"

master_ip="192.168.11.100"
ssh_user="ampere"
ssh_opts=(
  -o BatchMode=yes
  -o ConnectTimeout=5
  -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null
)

namespace="ampere"
connector="ampere-source-cdc-pg18"
connect_pod="ampere-cdc-connect-connect-0"

vm_names=(
  ampere-k8s-master
  ampere-k8s-node1
  ampere-k8s-node2
  ampere-k8s-node3
  ampere-k8s-node4
)

vm_ips=(
  192.168.11.100
  192.168.11.101
  192.168.11.102
  192.168.11.103
  192.168.11.104
)

ready_nodes=(
  node/ampere-k8s-master
  node/ampere-k8s-node1
  node/ampere-k8s-node2
  node/ampere-k8s-node3
  node/ampere-k8s-node4
)

port_timeout_seconds=600
cluster_timeout_seconds=900
workload_timeout_seconds=900
connector_timeout_seconds=180

log() {
  printf '[%s] %s\n' "$(date -Is)" "$*"
}

exec 9>"$lock_file"
if ! flock -n 9; then
  log "Another ampere window operation is already running; skipping start"
  exit 0
fi

remote_kubectl() {
  timeout 30s sudo -u oppie ssh "${ssh_opts[@]}" \
    "${ssh_user}@${master_ip}" "kubectl $*"
}

wait_for_port() {
  local host="$1"
  local port="$2"
  local label="$3"
  local deadline=$((SECONDS + port_timeout_seconds))

  while (( SECONDS < deadline )); do
    if nc -z -w 3 "$host" "$port" >/dev/null 2>&1; then
      log "$label is reachable on $host:$port"
      return 0
    fi

    sleep 5
  done

  log "ERROR: Timed out waiting for $label"
  return 1
}

wait_for_cluster() {
  local deadline=$((SECONDS + cluster_timeout_seconds))

  while (( SECONDS < deadline )); do
    if remote_kubectl wait --for=condition=Ready \
      "${ready_nodes[@]}" --timeout=15s >/dev/null 2>&1; then
      log "Kubernetes nodes are Ready"
      return 0
    fi

    sleep 10
  done

  log "ERROR: Kubernetes readiness timed out"
  return 1
}

wait_for_workload() {
  local ns="$1"
  local resource="$2"
  local deadline=$((SECONDS + workload_timeout_seconds))

  log "Waiting for $resource in $ns"

  while (( SECONDS < deadline )); do
    if remote_kubectl -n "$ns" rollout status \
      "$resource" --timeout=15s >/dev/null 2>&1; then
      log "$resource is Ready"
      return 0
    fi

    sleep 10
  done

  log "ERROR: Readiness timed out for $resource"
  return 1
}

wait_for_pod() {
  local pod="$1"
  local deadline=$((SECONDS + workload_timeout_seconds))

  log "Waiting for pod $pod"

  while (( SECONDS < deadline )); do
    if remote_kubectl -n "$namespace" wait \
      --for=condition=Ready "pod/$pod" \
      --timeout=15s >/dev/null 2>&1; then
      log "Pod $pod is Ready"
      return 0
    fi

    sleep 10
  done

  log "ERROR: Readiness timed out for pod $pod"
  return 1
}

start_connector() {
  local deadline
  local status

  log "Requesting Debezium connector start"

  remote_kubectl \
    -n "$namespace" patch kafkaconnector "$connector" \
    --type=merge \
    "-p '{\"spec\":{\"state\":\"running\"}}'"

  deadline=$((SECONDS + connector_timeout_seconds))

  while (( SECONDS < deadline )); do
    if status=$(remote_kubectl \
      -n "$namespace" exec "$connect_pod" -- \
      curl -fsS --max-time 10 \
      "http://localhost:8083/connectors/${connector}/status"); then

      if jq -e '
        .connector.state == "RUNNING"
        and (.tasks | length == 1)
        and all(.tasks[]; .state == "RUNNING")
      ' <<< "$status" >/dev/null; then
        log "Debezium connector and task are RUNNING"
        return 0
      fi
    fi

    sleep 5
  done

  log "ERROR: Debezium startup timed out"
  return 1
}

rm -f "$window_flag"

# Start the control plane and workers.
for vm in "${vm_names[@]}"; do
  state=$(virsh domstate "$vm")

  case "$state" in
    running)
      log "$vm already running"
      ;;
    "shut off")
      log "Starting $vm"
      virsh start "$vm" >/dev/null
      ;;
    *)
      log "ERROR: Unexpected state for $vm: $state"
      exit 1
      ;;
  esac
done

# Wait for SSH and Kubernetes API availability.
for idx in "${!vm_names[@]}"; do
  wait_for_port "${vm_ips[$idx]}" 22 "${vm_names[$idx]} ssh"
done

wait_for_port "$master_ip" 6443 "Kubernetes API"
wait_for_cluster

# Wait for networking and CDC dependencies.
wait_for_workload kube-system daemonset/cilium
wait_for_workload kube-system daemonset/cilium-envoy

wait_for_pod postgresql-0
wait_for_pod ampere-cdc-single-0
wait_for_pod "$connect_pod"

wait_for_workload "$namespace" deployment/apicurio-registry
wait_for_workload "$namespace" deployment/ampere-cdc-entity-operator

# Resume CDC only after its dependencies are ready.
start_connector

touch "$window_flag"
log "Daily window marked ready"
