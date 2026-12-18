#!/bin/sh
set -eu

[ "$#" -eq 5 ] || {
    echo "Usage: $0 bind-address port allowed-client-cidr broker-node node-port" >&2
    exit 2
}

state_dir="$HOME/.local/state/bohr"
mkdir -p "$state_dir"
exec /usr/bin/flock -n "$state_dir/kafka-lan.lock" /usr/bin/socat \
    "TCP4-LISTEN:$2,bind=$1,range=$3,reuseaddr,fork" \
    "TCP4:$4:$5"
