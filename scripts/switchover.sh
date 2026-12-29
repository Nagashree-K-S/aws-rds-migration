#!/usr/bin/env bash
# Move the application from one side to the other, in either direction.
# Called by 04_cutover.sh and rollback.sh.
# Usage: switchover.sh <cutover|rollback> [--yes] [--counts-only]
source "$(dirname "$0")/lib.sh"

case "${1:-}" in
  cutover)  from=source to=target current=forward next=reverse ;;
  rollback) from=target to=source current=reverse next=forward ;;
  *) die "usage: switchover.sh <cutover|rollback> [--yes] [--counts-only]" ;;
esac
name=$1; shift
validate_args=()
for arg in "$@"; do
  case "$arg" in
    --yes) ASSUME_YES=1 ;;
    --counts-only) validate_args+=(--counts-only) ;;
    *) die "unknown option $arg" ;;
  esac
done
max_lag="${MAX_LAG_BYTES:-16777216}" catchup_s="${CATCHUP_TIMEOUT_S:-120}"

other_sessions() {
  q "$from" -c "SELECT format('%s (%s, pid %s)', usename, application_name, pid) FROM pg_stat_activity
    WHERE datname = current_database() AND backend_type = 'client backend'
      AND application_name <> 'rds_migration' AND usename NOT IN ('$APP_USER', 'rdsadmin')"
}

# ---- 1. Checks and slow work, while the application is still running ----------
[[ "$(cat "$ACTIVE_FILE" 2>/dev/null || echo source)" == "$from" ]] || die "the application is not on the $from side; nothing to $name"
subscription_exists "$current" || die "no $current replication is running"
[[ "$(tables_not_ready "$current")" == 0 ]] || die "the initial copy has not finished"
lag=$(lag_bytes "$current")
[[ -n "$lag" ]] || die "the replication slot is missing"
((lag <= max_lag)) || die "lag is $lag bytes, over the limit of $max_lag; wait and try again"
others=$(other_sessions)
[[ -z "$others" ]] || die "close these sessions on the $from side first, they could still write: ${others//$'\n'/; }"
ensure_publication "$next"
q "$to" -c "SET client_min_messages = error" -c "ANALYZE"
confirm "About to $name: the application stops writing to the $from side and moves to the $to side."

# ---- 2. The outage -------------------------------------------------------------
blocked=0
undo() {
  local rc=$?
  ((blocked)) || exit "$rc"
  set +e
  warn "$name failed; returning the application to the $from side"
  drop_subscription "$next"
  set_direction "$current"
  q "$SUB_SIDE" -c "ALTER SUBSCRIPTION $SUB ENABLE"
  if q "$from" -c "ALTER ROLE \"$APP_USER\" LOGIN"; then warn "the application is back on the $from side; no data was lost"
  else warn "RUN THIS BY HAND on the $from side: ALTER ROLE \"$APP_USER\" LOGIN;"; fi
  exit "$((rc == 0 ? 1 : rc))"
}
trap undo EXIT
trap 'exit 130' INT TERM

report="$STATE_DIR/${name}_$(date +%Y%m%dT%H%M%S).txt"
t0=$(now_ms) prev=$t0
step() { local t; t=$(now_ms); printf '%-34s %6d ms\n' "$1" $((t - prev)) | tee -a "$report"; prev=$t; }

blocked=1
q "$from" <<SQL
ALTER ROLE "$APP_USER" NOLOGIN;
DO \$\$
BEGIN
  FOR i IN 1..100 LOOP
    PERFORM pg_stat_clear_snapshot();
    PERFORM pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = '$APP_USER' AND datname = current_database();
    IF NOT FOUND THEN RETURN; END IF;
    PERFORM pg_sleep(0.05);
  END LOOP;
  RAISE EXCEPTION 'application sessions would not close';
END \$\$;
SQL
others=$(other_sessions)
[[ -z "$others" ]] || die "new sessions appeared on the $from side: ${others//$'\n'/; }"
step "stop writes on $from"

# A committed marker forces every earlier transaction to disk. Once the
# subscriber confirms this position, it has everything.
set_direction "$current"
q "$from" >/dev/null <<SQL
SELECT pg_logical_emit_message(true, 'rds_migration', '$name');
DO \$\$
DECLARE
  goal     pg_lsn := pg_current_wal_lsn();
  deadline timestamptz := clock_timestamp() + interval '$catchup_s seconds';
BEGIN
  WHILE NOT EXISTS (SELECT 1 FROM pg_replication_slots WHERE slot_name = '$SUB' AND confirmed_flush_lsn >= goal) LOOP
    IF clock_timestamp() > deadline THEN RAISE EXCEPTION 'the $to side did not catch up in $catchup_s seconds'; END IF;
    PERFORM pg_sleep(0.05);
  END LOOP;
END \$\$;
SQL
step "last changes applied on $to"

# Logical replication does not copy sequence positions.
q "$from" -c "SELECT format('SELECT setval(%L, %s, %L);', format('%I.%I', schemaname, sequencename),
                            coalesce(last_value, start_value), last_value IS NOT NULL) FROM pg_sequences" \
  | q "$to" >/dev/null
step "sequences copied"

"$ROOT/scripts/validate.sh" "${validate_args[@]}"
step "data validated"

q "$to" <<'SQL'
SELECT format('REFRESH MATERIALIZED VIEW %I.%I', n.nspname, c.relname)
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE c.relkind = 'm' ORDER BY c.oid
\gexec
SQL
step "materialized views refreshed"

# Start replication the other way before the first new write, so the side we
# are leaving stays current and we can return without losing data.
set_direction "$current"
q "$SUB_SIDE" -c "ALTER SUBSCRIPTION $SUB DISABLE"
create_subscription "$next" false
step "$next replication started"

q "$to" -c "ALTER ROLE \"$APP_USER\" LOGIN"
blocked=0   # new writes can now exist on the new side: do not undo after this
echo "$to" > "$ACTIVE_FILE"
step "application enabled on $to"
printf '%-34s %6d ms\n' "TOTAL OUTAGE" $(($(now_ms) - t0)) | tee -a "$report"

# ---- 3. Clean up, with the application running ----------------------------------
drop_subscription "$current" || die "$name succeeded, but the old $current subscription is still there: drop it, or its slot will fill the disk"
log "$name finished. Report: $report"
