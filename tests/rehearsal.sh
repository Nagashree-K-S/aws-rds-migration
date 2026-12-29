#!/usr/bin/env bash
# Runs the real migration scripts against pairs of local PostgreSQL servers.
# Usage: rehearsal.sh [cutover|rollback|failure]   (default: all, in parallel)
# KEEP=1 leaves the servers running afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# == 0 ]]; then
  mkdir -p .state
  parts=(cutover rollback failure) pids=() rc=0
  for p in "${parts[@]}"; do "$0" "$p" > ".state/test_$p.log" 2>&1 & pids+=($!); done
  for pid in "${pids[@]}"; do wait "$pid" || rc=1; done
  for p in "${parts[@]}"; do echo "=== $p"; cat ".state/test_$p.log"; done
  exit "$rc"
fi

export CLUSTER_NAME="test_$1" ASSUME_YES=1
export MIGRATION_ENV="$PWD/.env.$CLUSTER_NAME"
state=".state/$CLUSTER_NAME"
case "$1" in
  cutover)  export SRC_PORT=55442 TGT_PORT=55443 ;;
  rollback) export SRC_PORT=55452 TGT_PORT=55453 ;;
  failure)  export SRC_PORT=55462 TGT_PORT=55463 ;;
  *) echo "unknown test $1" >&2; exit 2 ;;
esac

pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; exit 1; }
refuses() { # <text expected in the output> <description> <command...>
  local want=$1 what=$2 out; shift 2
  if out=$("$@" 2>&1); then echo "$out"; fail "$what: command succeeded"; fi
  grep -qF "$want" <<< "$out" || { echo "$out"; fail "$what: failed for another reason"; }
  pass "$what"
}
sql() { ( source scripts/lib.sh; db "$@" ); }

bg=""
start_workload() { scripts/workload.sh run 600 & bg=$!; }
stop_workload() { touch "$state/workload.stop"; wait "$bg"; bg=""; }
let_app_write() { # wait until the application has written to this side again
  local before now deadline=$((SECONDS + 20))
  before=$(grep -c " $1 " "$state/workload.acks" || true)
  until now=$(grep -c " $1 " "$state/workload.acks" || true); ((now >= before + 3)); do
    ((SECONDS < deadline)) || fail "the application is not writing to the $1 side"
    sleep 0.2
  done
}

cleanup() {
  local rc=$? s
  touch "$state/workload.stop" 2>/dev/null || true
  [[ -z "$bg" ]] || wait "$bg" 2>/dev/null || true
  if ((rc != 0)); then
    for s in source target; do echo "--- $s log"; tail -n 15 ".local/$CLUSTER_NAME/$s.log" || true; done
  fi
  [[ -n "${KEEP:-}" ]] || local/cluster.sh destroy
  exit "$rc"
}
local/cluster.sh destroy
trap cleanup EXIT
local/cluster.sh up 1

case "$1" in
cutover)
  scripts/01_preflight.sh
  scripts/02_schema.sh
  start_workload            # the application writes during the initial copy too
  scripts/03_replicate.sh
  let_app_write source
  scripts/04_cutover.sh;  pass "cutover while the application is writing"
  let_app_write target
  stop_workload
  scripts/workload.sh verify; pass "no acknowledged order was lost"
  scripts/status.sh
  refuses "is not permitted to log in" "application is blocked on the source" sql source app -c "SELECT 1"
  scripts/05_finalize.sh; pass "finalize leaves no replication slots" ;;

rollback)
  scripts/02_schema.sh; scripts/03_replicate.sh
  start_workload
  scripts/04_cutover.sh;  let_app_write target
  scripts/rollback.sh;    let_app_write source; pass "rollback while the application is writing"
  scripts/04_cutover.sh;  let_app_write target; pass "second cutover without a new copy"
  stop_workload
  scripts/workload.sh verify; pass "no acknowledged order was lost across three switches" ;;

failure)
  sql source admin -c "CREATE TABLE shop.no_key (x int)"
  refuses "shop.no_key" "preflight rejects a table without a key" scripts/01_preflight.sh
  sql source admin -c "DROP TABLE shop.no_key"
  scripts/02_schema.sh; scripts/03_replicate.sh
  scripts/validate.sh; pass "validation passes on equal data"

  sql target admin -c "UPDATE shop.products SET weight_kg = weight_kg + 0.001 WHERE product_id = 7"
  refuses "shop.products" "validation finds one changed value" scripts/validate.sh

  # Cutover must notice the bad data, then put the application back.
  refuses "back on the source side" "cutover undoes itself on bad data" scripts/04_cutover.sh
  [[ -n "$(sql source app -c "SELECT shop.place_order()")" ]] || fail "application cannot write to the source"
  pass "application works on the source after the failed cutover"
  weight=$(sql source admin -c "SELECT weight_kg FROM shop.products WHERE product_id = 7")
  sql target admin -c "UPDATE shop.products SET weight_kg = $weight WHERE product_id = 7"

  # A forgotten admin session must stop cutover before any outage starts.
  ( source scripts/lib.sh; export PGAPPNAME=forgotten; q source -c "SELECT pg_sleep(8)" >/dev/null ) & bg=$!
  sleep 1
  refuses "close these sessions" "cutover refuses while another session is open" scripts/04_cutover.sh
  wait "$bg"; bg=""
  scripts/04_cutover.sh; pass "cutover works once the problems are fixed" ;;
esac
echo "ALL PASSED ($1)"
