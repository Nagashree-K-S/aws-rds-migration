#!/usr/bin/env bash
# Shared configuration and helpers. Source this file; do not run it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${MIGRATION_ENV:-$ROOT/.env}"

log()  { printf '%s  %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '%s  WARN  %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die()  { printf '%s  ERROR %s\n' "$(date +%H:%M:%S)" "$*" >&2; exit 1; }
now_ms() { date +%s%3N; }
need() { local c; for c in "$@"; do command -v "$c" >/dev/null || die "'$c' is not on PATH (see README, Prerequisites)"; done; }

confirm() {
  [[ "${ASSUME_YES:-0}" == 1 ]] && return 0
  local reply
  read -r -p "$1 Type 'yes' to continue: " reply
  [[ "$reply" == yes ]] || die "cancelled"
}

[[ -f "$ENV_FILE" ]] || die "no config at $ENV_FILE (copy .env.example to .env)"
# shellcheck disable=SC1090
source "$ENV_FILE"

STATE_DIR="${STATE_DIR:-$ROOT/.state}"
mkdir -p "$STATE_DIR"
# shellcheck disable=SC2034  # used by the scripts that source this file
ACTIVE_FILE="$STATE_DIR/active_endpoint"   # which side the application uses

if [[ "${TARGET_MODE:-}" == aws ]]; then
  # shellcheck source=scripts/aws/target.sh
  source "$ROOT/scripts/aws/target.sh"
fi

for v in SOURCE_HOST SOURCE_PORT SOURCE_DB SOURCE_ADMIN_USER SOURCE_ADMIN_PASSWORD \
         TARGET_HOST TARGET_PORT TARGET_DB TARGET_ADMIN_USER TARGET_ADMIN_PASSWORD \
         SOURCE_HOST_FROM_TARGET SOURCE_PORT_FROM_TARGET \
         APP_USER APP_PASSWORD REPL_USER REPL_PASSWORD; do
  [[ -n "${!v:-}" ]] || die "$v is not set (check $ENV_FILE)"
done
[[ "$REPL_PASSWORD" =~ ^[A-Za-z0-9]+$ ]] || die "REPL_PASSWORD must be letters and digits only"
need psql

export PGAPPNAME=rds_migration PGCLIENTENCODING=UTF8 PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-10}"

CONN_SOURCE="host=$SOURCE_HOST port=$SOURCE_PORT dbname=$SOURCE_DB sslmode=${SOURCE_SSLMODE:-prefer}"
# host is what the TLS certificate is checked against; hostaddr is where the
# connection really goes (the local end of the tunnel).
CONN_TARGET="host=$TARGET_HOST port=$TARGET_PORT dbname=$TARGET_DB sslmode=${TARGET_SSLMODE:-verify-full}"
[[ -z "${TARGET_HOSTADDR:-}" ]]    || CONN_TARGET+=" hostaddr=$TARGET_HOSTADDR"
[[ -z "${TARGET_SSLROOTCERT:-}" ]] || CONN_TARGET+=" sslrootcert='$TARGET_SSLROOTCERT'"

# db <source|target> <admin|app> [psql args]: SQL on stdin or with -c.
# Passwords go through the environment, never the command line.
db() {
  local conn user pass
  case "$1" in
    source) conn=$CONN_SOURCE user=$SOURCE_ADMIN_USER pass=$SOURCE_ADMIN_PASSWORD ;;
    target) conn=$CONN_TARGET user=$TARGET_ADMIN_USER pass=$TARGET_ADMIN_PASSWORD ;;
    *) die "db: unknown side '$1'" ;;
  esac
  if [[ "$2" == app ]]; then
    user=$APP_USER pass=$APP_PASSWORD   # APP_PASSWORD belongs to the target
    [[ "$1" == target ]] || pass=${SOURCE_APP_PASSWORD:-$APP_PASSWORD}
  fi
  shift 2
  PGPASSWORD="$pass" psql "$conn user=$user" -X -qAt -v ON_ERROR_STOP=1 "$@" | tr -d '\r'
}
q() { local side=$1; shift; db "$side" admin "$@"; }

# Ordinary permanent tables, including leaf partitions, not owned by an extension.
USER_TABLES="
  SELECT c.oid, n.nspname, c.relname, c.relreplident
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.relkind = 'r' AND c.relpersistence = 'p'
    AND n.nspname NOT IN ('pg_catalog', 'information_schema')
    AND NOT EXISTS (SELECT 1 FROM pg_depend d
                    WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e')"

# ---- replication --------------------------------------------------------------
# forward: source -> target (the migration)
# reverse: target -> source (keeps the old server current, for rollback)
set_direction() {
  case "$1" in
    forward) PUB_SIDE=source SUB_SIDE=target PUB=mig_pub     SUB=mig_sub ;;
    reverse) PUB_SIDE=target SUB_SIDE=source PUB=mig_rev_pub SUB=mig_rev_sub ;;
    *) die "unknown direction '$1'" ;;
  esac
}

# Tables are listed one by one: FOR ALL TABLES needs superuser, which RDS never gives.
ensure_publication() {
  set_direction "$1"
  q "$PUB_SIDE" -v pub="$PUB" <<SQL
SELECT format('CREATE PUBLICATION %I FOR TABLE %s', :'pub',
              string_agg(format('%I.%I', nspname, relname), ', '))
FROM ($USER_TABLES) t
WHERE NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = :'pub')
HAVING count(*) > 0
\gexec
SQL
}

create_subscription() { # <direction> <copy_data: true|false>
  set_direction "$1"
  local conn=$CONN_TARGET
  [[ "$1" == forward ]] && conn="host=$SOURCE_HOST_FROM_TARGET port=$SOURCE_PORT_FROM_TARGET dbname=$SOURCE_DB sslmode=${SOURCE_SSLMODE_FROM_TARGET:-prefer}"
  MIG_CONN="$conn user=$REPL_USER password=$REPL_PASSWORD" \
    q "$SUB_SIDE" -v sub="$SUB" -v pub="$PUB" -v copy="$2" <<'SQL'
SET client_min_messages = warning;
\getenv conn MIG_CONN
CREATE SUBSCRIPTION :"sub" CONNECTION :'conn' PUBLICATION :"pub" WITH (copy_data = :copy);
SQL
}

drop_subscription() {
  set_direction "$1"
  q "$SUB_SIDE" -c "SET client_min_messages = warning" -c "DROP SUBSCRIPTION IF EXISTS $SUB"
}

subscription_exists() {
  set_direction "$1"
  [[ "$(q "$SUB_SIDE" -c "SELECT count(*) FROM pg_subscription s JOIN pg_database d ON d.oid = s.subdbid
                          WHERE d.datname = current_database() AND subname = '$SUB'")" == 1 ]]
}

# Number of tables whose initial copy has not finished.
tables_not_ready() {
  set_direction "$1"
  q "$SUB_SIDE" -c "SELECT count(*) FROM pg_subscription_rel r JOIN pg_subscription s ON s.oid = r.srsubid
                    WHERE s.subname = '$SUB' AND r.srsubstate <> 'r'"
}

# Bytes of WAL the subscriber has not confirmed. Empty if the slot is missing.
lag_bytes() {
  set_direction "$1"
  q "$PUB_SIDE" -c "SELECT pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)::bigint
                    FROM pg_replication_slots WHERE slot_name = '$SUB'"
}
