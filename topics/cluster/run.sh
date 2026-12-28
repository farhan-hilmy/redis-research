#!/usr/bin/env bash
# Usage: ./run.sh up | health | bench | down | status | logs
#   up     start 6 nodes, create the cluster (3 primaries, 1 replica each)
#   health check cluster state and save a snapshot to results/health-*.csv
#   bench  check health, then a short cluster-mode benchmark -> results/bench-*.csv
#   down   stop and remove containers and volumes
set -euo pipefail
TOPIC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../shared/benchmark/lib.sh
source "$TOPIC_DIR/../../shared/benchmark/lib.sh"

NODES=(redis-node-1 redis-node-2 redis-node-3 redis-node-4 redis-node-5 redis-node-6)
EXPECTED_PRIMARIES=3
EXPECTED_REPLICAS=3

state() { field redis-node-1 cluster_state CLUSTER INFO; }

# count_role <master|slave>: nodes with that role in CLUSTER NODES
count_role() {
  rcli redis-node-1 CLUSTER NODES | awk -v r="$1" '$3 ~ ("(^|,)" r "(,|$)") { n++ } END { print n + 0 }'
}

up() {
  log "starting project $PROJECT"
  compose up -d --wait
  if [[ "$(state)" == "ok" ]]; then
    log "cluster already created"
    return
  fi
  # redis-cli --cluster create wants IP addresses, so look them up by name.
  local addrs=() n ip
  for n in "${NODES[@]}"; do
    ip="$(compose exec -T redis-node-1 getent hosts "$n" | awk '{ print $1 }' | tr -d '\r')"
    [[ -n "$ip" ]] || fail "could not resolve $n"
    addrs+=("$ip:6379")
  done
  log "creating cluster: ${addrs[*]}"
  compose exec -T redis-node-1 redis-cli --cluster create "${addrs[@]}" \
    --cluster-replicas 1 --cluster-yes
  local i
  for i in $(seq 1 30); do
    [[ "$(state)" == "ok" && "$(count_role slave)" == "$EXPECTED_REPLICAS" ]] && return 0
    sleep 1
  done
  fail "cluster did not reach state ok with $EXPECTED_REPLICAS replicas within 30s"
}

snapshot() {
  { kv_rows redis-node-1 CLUSTER INFO
    for n in "${NODES[@]}"; do kv_rows "$n" INFO server replication; done
  } | save_health "$1"
}

health() {
  local s p r slots
  s="$(state)"; p="$(count_role master)"; r="$(count_role slave)"
  slots="$(field redis-node-1 cluster_slots_ok CLUSTER INFO)"
  [[ "$s" == "ok" ]] || fail "cluster_state is '$s', expected 'ok' (did you run ./run.sh up?)"
  [[ "$slots" == "16384" ]] || fail "only $slots of 16384 slots are ok"
  [[ "$p" == "$EXPECTED_PRIMARIES" ]] || fail "$p primaries, expected $EXPECTED_PRIMARIES"
  [[ "$r" == "$EXPECTED_REPLICAS" ]] || fail "$r replicas, expected $EXPECTED_REPLICAS"
  snapshot "check"
  log "healthy: cluster_state ok, 16384 slots ok, $p primaries, $r replicas"
}

bench() {
  # --cluster: redis-benchmark sends each key to the node that owns its slot.
  # -r spreads keys over many slots so all three primaries get traffic.
  bench_run "cluster-set-get" redis-node-1 "set,get" --cluster -r 100000
}

main "$@"
