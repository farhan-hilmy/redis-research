#!/usr/bin/env bash
# Shared helpers for topics/<name>/run.sh.
#
# Usage inside a topic's run.sh:
#   TOPIC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
#   source "$TOPIC_DIR/../../shared/benchmark/lib.sh"
#   up() { ... }; health() { ... }; bench() { ... }
#   main "$@"
set -euo pipefail

# Stop Git Bash on Windows from rewriting arguments that look like paths.
export MSYS_NO_PATHCONV=1

: "${TOPIC_DIR:?set TOPIC_DIR before sourcing lib.sh}"
REPO_ROOT="$(cd "$TOPIC_DIR/../.." && pwd)"
TOPIC="$(basename "$TOPIC_DIR")"
PROJECT="redis-research-${TOPIC}"   # own Docker project per topic
RESULTS_DIR="$TOPIC_DIR/results"

# One id per ./run.sh call, so every file written by one call shares it.
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)"
RUN_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Shared pins and defaults, then optional per-topic overrides (exported so
# docker compose can use them for ${VAR} interpolation).
set -a
# shellcheck disable=SC1091
source "$REPO_ROOT/shared/versions.env"
# shellcheck disable=SC1091
source "$REPO_ROOT/shared/benchmark/bench.env"
if [[ -f "$TOPIC_DIR/topic.env" ]]; then
  # shellcheck disable=SC1091
  source "$TOPIC_DIR/topic.env"
fi
set +a

# Container engine that runs the containers (Docker or Podman), recorded in
# every result file. Uses whatever docker context/DOCKER_HOST is active.
engine() {
  local e
  e="$(docker version --format '{{(index .Server.Components 0).Name}} {{(index .Server.Components 0).Version}}' 2>/dev/null | tr -d '\r')"
  [[ "$e" == Engine* ]] && e="Docker $e"
  printf '%s' "${e:-unknown}"
}

log()  { printf '>> %s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# On Git Bash (Windows) turn /d/x/y into D:/x/y for the docker CLI.
native_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

compose() {
  docker compose --project-name "$PROJECT" --project-directory "$(native_path "$TOPIC_DIR")" \
    -f "$(native_path "$TOPIC_DIR/docker-compose.yml")" "$@"
}

# rcli <service> <redis-cli args...>  (Windows line endings stripped)
rcli() {
  local svc="$1"; shift
  compose exec -T "$svc" redis-cli "$@" | tr -d '\r'
}

# field <service> <key> <redis-cli args...>  — value of "key:value" in the output,
# e.g. field primary connected_slaves INFO replication
field() {
  local svc="$1" key="$2"; shift 2
  # (no early "exit" in awk: that could break the pipe and trip pipefail)
  rcli "$svc" "$@" | awk -F: -v k="$key" '$1 == k && !done { print substr($0, length(k) + 2); done = 1 }'
}

# kv_rows <service> <redis-cli args...>
# Turns "key:value" output (INFO, CLUSTER INFO) into CSV rows: node,key,value
kv_rows() {
  local svc="$1"; shift
  rcli "$svc" "$@" | awk -v node="$svc" '
    /^[A-Za-z0-9_]+:/ {
      k = $0; sub(/:.*/, "", k)
      v = substr($0, length(k) + 2); gsub(/"/, "\"\"", v)
      printf "\"%s\",\"%s\",\"%s\"\n", node, k, v
    }'
}

# save_health <label>  — reads node,key,value rows on stdin, writes raw CSV.
save_health() {
  local label="$1" out
  mkdir -p "$RESULTS_DIR"
  out="$RESULTS_DIR/health-${RUN_ID}-${label}.csv"
  {
    echo '"run_id","timestamp_utc","label","node","key","value"'
    { printf '"host","engine","%s"\n' "$(engine)"; cat; } \
      | awk -v p="\"$RUN_ID\",\"$RUN_TS\",\"$label\"," 'NF { print p $0 }'
  } > "$out"
  log "saved ${out#"$REPO_ROOT"/}"
}

# bench_run <scenario> <host> <tests> [extra redis-benchmark args...]
# Runs redis-benchmark from the separate "bench" client container and saves
# its raw CSV output, with metadata columns added in front.
bench_run() {
  local scenario="$1" host="$2" tests="$3"; shift 3
  local out raw
  mkdir -p "$RESULTS_DIR"
  out="$RESULTS_DIR/bench-${RUN_ID}-${scenario}.csv"
  log "benchmark '$scenario': $tests against $host ($BENCH_REQUESTS requests, $BENCH_CLIENTS clients, ${BENCH_DATA_SIZE}B values)"
  raw="$(compose run --rm --no-deps -T bench redis-benchmark -h "$host" -p 6379 --csv \
          -n "$BENCH_REQUESTS" -c "$BENCH_CLIENTS" -d "$BENCH_DATA_SIZE" -t "$tests" "$@" \
        | tr -d '\r')"
  # Keep only CSV lines (header + one row per test).
  raw="$(printf '%s\n' "$raw" | grep '^"' || true)"
  [[ "$(printf '%s\n' "$raw" | wc -l)" -ge 2 ]] || fail "redis-benchmark returned no CSV rows"
  printf '%s\n' "$raw" | awk \
    -v meta="\"$RUN_ID\",\"$RUN_TS\",\"$TOPIC\",\"$scenario\",\"$(engine)\",\"$REDIS_IMAGE\",$BENCH_REQUESTS,$BENCH_CLIENTS,$BENCH_DATA_SIZE" '
      NR == 1 { print "\"run_id\",\"timestamp_utc\",\"topic\",\"scenario\",\"engine\",\"redis_image\",\"requests\",\"clients\",\"data_size\"," $0; next }
      { print meta "," $0 }' > "$out"
  log "saved ${out#"$REPO_ROOT"/}"
}

# Default commands; a topic's run.sh defines up/health/bench itself.
down()   { compose --profile tools down --volumes --remove-orphans; }
status() { compose ps; }
logs()   { compose logs --tail 100; }

main() {
  local cmd="${1:-}"
  case "$cmd" in
    up)     up; health ;;
    health) health ;;
    bench)  health; bench ;;
    down)   down ;;
    status) status ;;
    logs)   logs ;;
    *) echo "Usage: ./run.sh up|health|bench|down|status|logs"; exit 2 ;;
  esac
}
