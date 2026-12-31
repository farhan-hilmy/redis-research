#!/usr/bin/env bash
# Usage: ./run.sh up | health | bench | test | down | status | logs
#   up     start 3 Redis, 3 Sentinels and HAProxy, wait until all agree
#   health check the setup and save a snapshot to results/health-*.csv
#   bench  check health, then SET directly and through HAProxy
#   test <scenario> [variant] [rep]
#          run one failure test in its own project, then remove it
#          scenarios: failover quorum proxy   variants: basic minrep guarded dns
#   test-all [reps]   every test, four at a time
#   down   stop and remove containers and volumes
set -euo pipefail
TOPIC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Variants must be set before lib.sh loads topic.env.
VARIANT="basic"
[[ "${1:-}" == "test" ]] && VARIANT="${3:-basic}"
case "$VARIANT" in
  basic)   MIN_REPLICAS_TO_WRITE=0; HAPROXY_EXPECT='string role:master' ;;
  minrep)  MIN_REPLICAS_TO_WRITE=1; HAPROXY_EXPECT='string role:master' ;;
  guarded) MIN_REPLICAS_TO_WRITE=1
           HAPROXY_EXPECT='rstring "role:master[[:space:]]+connected_slaves:[1-9]"' ;;
  dns)     MIN_REPLICAS_TO_WRITE=0; HAPROXY_EXPECT='string role:master'; USE_HOSTNAMES=yes ;;
  *) echo "unknown variant: $VARIANT" >&2; exit 2 ;;
esac
# shellcheck source=../../shared/benchmark/lib.sh
source "$TOPIC_DIR/../../shared/benchmark/lib.sh"

SENTINELS=(sentinel-1 sentinel-2 sentinel-3)

# Ready: 2 replicas online, every Sentinel sees the others, HAProxy answers.
ready() {
  local s
  [[ "$(rcli redis-1 INFO replication | grep -c 'state=online')" == 2 ]] || return 1
  for s in "${SENTINELS[@]}"; do
    rcli "$s" -p 26379 INFO sentinel | grep -q 'status=ok,.*slaves=2,sentinels=3' || return 1
  done
  [[ "$(rcli redis-1 -h haproxy PING)" == "PONG" ]]
}

up() {
  local i
  log "starting project $PROJECT"
  compose up -d --wait
  for i in $(seq 1 30); do
    if ready 2>/dev/null; then return 0; fi
    sleep 1
  done
  fail "setup was not ready within 30 checks"
}

health() {
  ready || fail "replicas, Sentinels or HAProxy not ready"
  { for n in redis-1 redis-2 redis-3; do kv_rows "$n" INFO server replication; done
    for s in "${SENTINELS[@]}"; do kv_rows "$s" -p 26379 INFO sentinel; done
  } | save_health "check"
  log "healthy: 2 replicas online, 3 Sentinels agree, HAProxy answers"
}

bench() {
  bench_run "direct"      redis-1 "set"
  bench_run "via-haproxy" haproxy "set"
}

wait_line() { # wait_line <file> <pattern>
  local i
  for i in $(seq 1 100); do grep -q "$2" "$1" && return 0; sleep 0.2; done
  return 1
}

run_test() {
  local scenario="$1" rep="${2:-1}" duration raw pid name out
  case "$scenario" in
    failover) duration=45 ;; quorum) duration=30 ;; proxy) duration=20 ;;
    *) fail "unknown scenario: $scenario" ;;
  esac
  name="$scenario-$VARIANT-$rep"
  PROJECT="$PROJECT-$name"
  raw="$(mktemp)"
  trap 'compose --profile tools down --volumes --remove-orphans >/dev/null 2>&1 || true; rm -f "'"$raw"'"' EXIT
  up
  compose run --rm --no-deps -T probe python - "$duration" < "$TOPIC_DIR/probe.py" > "$raw" &
  pid=$!
  wait_line "$raw" '^READY' || fail "probe did not start"
  sleep 6
  case "$scenario" in
    failover) log "$name: kill primary";  compose kill redis-1 >/dev/null 2>&1
              sleep 16
              log "$name: old primary returns"; compose start redis-1 >/dev/null 2>&1 ;;
    quorum)   log "$name: stop 2 of 3 Sentinels, kill primary"
              compose kill sentinel-2 sentinel-3 >/dev/null 2>&1
              compose kill redis-1 >/dev/null 2>&1 ;;
    proxy)    log "$name: kill HAProxy for 3s"; compose kill haproxy >/dev/null 2>&1
              sleep 3; compose start haproxy >/dev/null 2>&1 ;;
  esac
  wait "$pid" || fail "probe failed"
  mkdir -p "$RESULTS_DIR"
  out="$RESULTS_DIR/test-${RUN_ID}-${name}.csv"
  { echo 'run_id,timestamp_utc,engine,redis_image,haproxy_image,down_after_ms,scenario,variant,rep,kind,t_or_scope,subject,value'
    tr -d '\r' < "$raw" | awk -v p="$RUN_ID,$RUN_TS,$(engine),$REDIS_IMAGE,$HAPROXY_IMAGE,$DOWN_AFTER_MS,$scenario,$VARIANT,$rep" '/^[ES],/ { print p "," $0 }'
  } > "$out"
  log "saved ${out#"$REPO_ROOT"/}"
}

# Every test, four at a time so they do not disturb each other's timing.
test_all() {
  local reps="${1:-3}" r v t i=0 bad=0 tests=() pids=() p
  tests=("quorum basic 1" "proxy basic 1" "failover dns 1")
  for r in $(seq 1 "$reps"); do
    for v in basic minrep guarded; do tests+=("failover $v $r"); done
  done
  for t in "${tests[@]}"; do
    i=$((i + 1))
    # shellcheck disable=SC2086
    NET="198.18.$i" "$TOPIC_DIR/run.sh" test $t & pids+=($!)
    if (( i % 4 == 0 || i == ${#tests[@]} )); then
      for p in "${pids[@]}"; do wait "$p" || bad=1; done
      pids=()
    fi
  done
  [[ $bad == 0 ]] || fail "at least one test failed to run"
}

case "${1:-}" in
  test)     run_test "${2:?scenario: failover, quorum or proxy}" "${4:-1}" ;;
  test-all) test_all "${2:-3}" ;;
  *)        main "$@" ;;
esac
