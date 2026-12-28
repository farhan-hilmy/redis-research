#!/usr/bin/env bash
# Usage: ./run.sh up | health | bench | down | status | logs
#   up     start 1 primary + 2 replicas and wait until replication is up
#   health check replication and save a snapshot to results/health-*.csv
#   bench  check health, then a short write benchmark on the primary and a
#          read benchmark on a replica -> results/bench-*.csv
#   down   stop and remove containers and volumes
set -euo pipefail
TOPIC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../shared/benchmark/lib.sh
source "$TOPIC_DIR/../../shared/benchmark/lib.sh"

REPLICAS=(replica-1 replica-2)

# Wait until both replicas report a working link to the primary.
wait_for_sync() {
  local i r ok
  for i in $(seq 1 30); do
    ok=0
    for r in "${REPLICAS[@]}"; do
      [[ "$(field "$r" master_link_status INFO replication)" == "up" ]] && ok=$((ok + 1))
    done
    [[ $ok -eq ${#REPLICAS[@]} ]] && return 0
    sleep 1
  done
  return 1
}

up() {
  log "starting project $PROJECT"
  compose up -d --wait
  wait_for_sync || fail "replicas did not finish syncing within 30s"
}

# snapshot <label>: raw INFO replication (+ version) from every node -> CSV
snapshot() {
  { kv_rows primary INFO server replication
    for r in "${REPLICAS[@]}"; do kv_rows "$r" INFO server replication; done
  } | save_health "$1"
}

health() {
  local role n r
  role="$(field primary role INFO replication)"
  n="$(field primary connected_slaves INFO replication)"
  [[ "$role" == "master" ]] || fail "primary role is '$role', expected 'master'"
  [[ "$n" == "${#REPLICAS[@]}" ]] || fail "primary has $n connected replicas, expected ${#REPLICAS[@]}"
  for r in "${REPLICAS[@]}"; do
    [[ "$(field "$r" role INFO replication)" == "slave" ]] || fail "$r is not a replica"
    [[ "$(field "$r" master_link_status INFO replication)" == "up" ]] || fail "$r link to primary is not up"
  done
  snapshot "check"
  log "healthy: primary has $n replicas, all links up"
}

bench() {
  bench_run "primary-write" primary   "set"
  bench_run "replica-read"  replica-1 "get"
  snapshot "after-bench"   # replication offsets right after the writes
}

main "$@"
