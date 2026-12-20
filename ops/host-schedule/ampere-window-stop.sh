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

shutdown_timeout_seconds=300
connector_timeout_seconds=180

vm_names=(
  ampere-k8s-node4
  ampere-k8s-node3
  ampere-k8s-node2
  ampere-k8s-node1
  ampere-k8s-master
)

log() {
  printf '[%s] %s\n' "$(date -Is)" "$*"
}

exec 9>"$lock_file"
if ! flock -n 9; then
  log "ERROR: Another ampere window operation is running"
  exit 1
fi

remote_kubectl() {
  timeout 30s sudo -u oppie ssh "${ssh_opts[@]}" \
    "${ssh_user}@${master_ip}" "kubectl $*"
}

is_stopped() {
  local state

  state=$(virsh domstate "$1") || return 1
  [[ "$state" == "shut off" ]]
}

stop_connector() {
  local deadline
  local status

  log "Requesting Debezium connector stop"

  remote_kubectl \
    -n "$namespace" patch kafkaconnector "$connector" \
    --type=merge \
    "-p '{\"spec\":{\"state\":\"stopped\"}}'"

  deadline=$((SECONDS + connector_timeout_seconds))

  while (( SECONDS < deadline )); do
    if status=$(remote_kubectl \
      -n "$namespace" exec "$connect_pod" -- \
      curl -fsS --max-time 10 \
      "http://localhost:8083/connectors/${connector}/status"); then

      if jq -e '
        .connector.state == "STOPPED"
        and .tasks == []
      ' <<< "$status" >/dev/null; then
        log "Debezium connector stopped"
        return 0
      fi
    fi

    sleep 5
  done

  log "ERROR: Debezium stop timed out"
  return 1
}

shutdown_vm() {
  local vm="$1"
  local deadline

  if is_stopped "$vm"; then
    log "$vm already stopped"
    return 0
  fi

  log "Requesting graceful shutdown for $vm via guest agent"

  if ! timeout 30s virsh shutdown "$vm" --mode agent; then
    log "WARNING: Shutdown command did not complete for $vm; checking VM state"
  fi

  deadline=$((SECONDS + shutdown_timeout_seconds))

  while (( SECONDS < deadline )); do
    if is_stopped "$vm"; then
      log "$vm is shut off"
      return 0
    fi

    sleep 5
  done

  if is_stopped "$vm"; then
    log "$vm is shut off"
    return 0
  fi

  log "ERROR: Graceful shutdown timed out for $vm"
  return 1
}


# Stop CDC before shutting down any running worker.
if ! is_stopped ampere-k8s-node3; then
  stop_connector
fi

# Stop workers before the control plane.
for vm in "${vm_names[@]}"; do
  shutdown_vm "$vm"
done

# Verify the final state of every VM.
for vm in "${vm_names[@]}"; do
  if ! is_stopped "$vm"; then
    log "ERROR: $vm is not shut off; aborting suspend"
    exit 1
  fi
done

sync
rm -f "$window_flag"
log "All VMs stopped; host is ready for suspend"
