#!/usr/bin/env bash
# A stand-in for the application: one small order after another, always to the
# active side. Records every order the database acknowledged.
# Usage: workload.sh run [seconds]   (create $STATE_DIR/workload.stop to end early)
#        workload.sh verify          (nothing lost? how long was the gap?)
PGCONNECT_TIMEOUT=3
source "$(dirname "$0")/lib.sh"
acks="$STATE_DIR/workload.acks" errs="$STATE_DIR/workload.errors" stop="$STATE_DIR/workload.stop"

case "${1:-}" in
  run)
    rm -f "$stop"; : > "$acks"; : > "$errs"; end=$((SECONDS + ${2:-60}))
    while ((SECONDS < end)) && [[ ! -f "$stop" ]]; do
      side=$(cat "$ACTIVE_FILE" 2>/dev/null || echo source)
      if ref=$(db "$side" app -c "SELECT shop.place_order()" 2>>"$errs") && [[ -n "$ref" ]]; then
        echo "$(now_ms) $side $ref" >> "$acks"
      fi
      sleep 0.05
    done
    log "Workload: $(wc -l < "$acks") orders acknowledged, $(grep -c "not permitted to log in" "$errs" || true) attempts refused during switchovers" ;;
  verify)
    [[ -s "$acks" ]] || die "no acknowledged orders recorded"
    # During a switchover the login is refused or the session is closed. Nothing else is acceptable.
    if grep -E "ERROR|FATAL|error:" "$errs" | grep -vE "not permitted to log in|terminating connection due to administrator command"; then
      die "the application saw unexpected errors"; fi
    side=$(cat "$ACTIVE_FILE") total=$(wc -l < "$acks")
    found=$({ echo "CREATE TEMP TABLE acked (ref uuid);"; echo "COPY acked FROM stdin;"; cut -d' ' -f3 "$acks"; echo '\.'
              echo "SELECT count(*) FROM acked JOIN shop.orders o ON o.client_ref = acked.ref;"; } | q "$side")
    awk 'NR > 1 && $1 - p > m {m = $1 - p} {p = $1} END {printf "Longest gap between successful orders: %d ms\n", m}' "$acks"
    [[ "$found" == "$total" ]] || die "$((total - found)) of $total acknowledged orders are missing on the $side side"
    log "All $total acknowledged orders are present on the $side side" ;;
  *) die "usage: workload.sh run [seconds] | verify" ;;
esac
