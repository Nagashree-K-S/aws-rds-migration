#!/usr/bin/env bash
# Show the state of replication in both directions.
source "$(dirname "$0")/lib.sh"
printf 'Application uses: %s\n' "$(cat "$ACTIVE_FILE" 2>/dev/null || echo source)"
for d in forward reverse; do
  if ! subscription_exists "$d"; then printf '%-8s not running\n' "$d"; continue; fi
  set_direction "$d"
  printf '%-8s %s -> %s\n' "$d" "$PUB_SIDE" "$SUB_SIDE"
  q "$PUB_SIDE" -c "SELECT format('  slot: active=%s wal_status=%s unconfirmed=%s', active, wal_status,
      pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)))
    FROM pg_replication_slots WHERE slot_name = '$SUB'"
  q "$SUB_SIDE" -c "SELECT format('  subscription: enabled=%s tables_ready=%s/%s apply_errors=%s sync_errors=%s', s.subenabled,
      (SELECT count(*) FROM pg_subscription_rel r WHERE r.srsubid = s.oid AND r.srsubstate = 'r'),
      (SELECT count(*) FROM pg_subscription_rel r WHERE r.srsubid = s.oid),
      st.apply_error_count, st.sync_error_count)
    FROM pg_subscription s JOIN pg_stat_subscription_stats st ON st.subid = s.oid WHERE s.subname = '$SUB'"
done
