#!/usr/bin/env bash
# Usage: ./run.sh up | health | bench | down | status | logs
#   up     start containers and wait until healthy
#   health check the setup and save a snapshot to results/health-*.csv
#   bench  check health, then run a short benchmark -> results/bench-*.csv
#   down   stop and remove containers and volumes
set -euo pipefail
TOPIC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../shared/benchmark/lib.sh
source "$TOPIC_DIR/../../shared/benchmark/lib.sh"

up() {
  log "starting project $PROJECT"
  compose up -d --wait
}

health() {
  [[ "$(rcli redis PING)" == "PONG" ]] || fail "redis did not answer PING"
  kv_rows redis INFO server | save_health "check"
  log "healthy: redis answers PING"
}

bench() {
  bench_run "single-node" redis "set,get"
}

main "$@"
