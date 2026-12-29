#!/usr/bin/env bash
# Start source -> target replication and wait for the initial copy to finish.
source "$(dirname "$0")/lib.sh"
timeout_s="${SYNC_TIMEOUT_S:-14400}"

ensure_repl_role() { # <side>
  REPL_PASSWORD="$REPL_PASSWORD" q "$1" -v u="$REPL_USER" <<'SQL'
\getenv p REPL_PASSWORD
SELECT format('CREATE ROLE %I', :'u') WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'u')
\gexec
ALTER ROLE :"u" LOGIN PASSWORD :'p';
-- RDS grants replication through a role; PostgreSQL uses an attribute.
SELECT CASE WHEN EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rds_replication')
            THEN format('GRANT rds_replication TO %I', :'u')
            ELSE format('ALTER ROLE %I REPLICATION', :'u') END
\gexec
SQL
}

log "Creating replication role $REPL_USER on both sides"
ensure_repl_role source
ensure_repl_role target
q source -c "GRANT pg_read_all_data TO \"$REPL_USER\""   # read access for the initial copy

ensure_publication forward
if subscription_exists forward; then log "Subscription already exists; checking progress"
else log "Creating subscription"; create_subscription forward true; fi

start=$SECONDS last=""
while :; do
  left=$(tables_not_ready forward)
  [[ "$left" == 0 ]] && break
  [[ "$left" == "$last" ]] || log "Initial copy: $left table(s) left"
  last=$left
  ((SECONDS - start < timeout_s)) || die "initial copy did not finish in ${timeout_s}s (see scripts/status.sh and the target log)"
  sleep 2
done
log "Initial copy finished in $((SECONDS - start))s"

# Replication does not carry planner statistics. Without this, the first
# queries after cutover would run with bad plans.
log "Collecting statistics on the target"
q target -c "SET client_min_messages = error" -c "ANALYZE"
[[ -f "$ACTIVE_FILE" ]] || echo source > "$ACTIVE_FILE"
log "Replicating. Next: scripts/status.sh, scripts/validate.sh, scripts/04_cutover.sh"
