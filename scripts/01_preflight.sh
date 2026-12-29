#!/usr/bin/env bash
# Read-only checks: can this database be moved with logical replication?
source "$(dirname "$0")/lib.sh"

fails=0
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fails=$((fails + 1)); }
note() { printf '  warn  %s\n' "$*"; }
# empty <query result> <ok text> <fail text>
empty() { if [[ -z "$1" ]]; then ok "$2"; else bad "$3: ${1//$'\n'/, }"; fi; }

log "Source: $SOURCE_HOST:$SOURCE_PORT/$SOURCE_DB"
src_ver=$(q source -c "SELECT current_setting('server_version_num')::int / 10000")
if ((src_ver >= 14)); then ok "PostgreSQL $src_ver"; else bad "PostgreSQL $src_ver (these scripts need 14 or later)"; fi
ok "database size $(q source -c "SELECT pg_size_pretty(pg_database_size(current_database()))")"

wal=$(q source -c "SHOW wal_level")
if [[ "$wal" == logical ]]; then ok "wal_level = logical"; else bad "wal_level = $wal (set to logical, then restart)"; fi

free=$(q source -c "SELECT current_setting('max_replication_slots')::int - count(*) FROM pg_replication_slots")
if ((free >= 4)); then ok "$free free replication slots"; else bad "$free free replication slots (need 4: apply plus table sync)"; fi

empty "$(q source -c "SELECT format('%I.%I', nspname, relname) FROM ($USER_TABLES) t
  WHERE relreplident = 'n'
     OR (relreplident = 'd' AND NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = t.oid AND i.indisprimary))")" \
  "every table has a primary key or replica identity" \
  "tables without one (UPDATE and DELETE would fail on the source)"

empty "$(q source -c "SELECT count(*) || ' large objects' FROM pg_largeobject_metadata HAVING count(*) > 0")" \
  "no large objects" "not copied by logical replication"

empty "$(q source -c "SELECT format('%I.%I', n.nspname, c.relname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE c.relkind = 'r' AND c.relpersistence = 'u'")" \
  "no unlogged tables" "unlogged tables are not replicated"

empty "$(q source -c "SELECT rolname FROM pg_roles WHERE rolname = '$APP_USER' AND rolsuper")" \
  "application role is not a superuser" "superuser application role"
[[ -n "$(q source -c "SELECT 1 FROM pg_roles WHERE rolname = '$APP_USER'")" ]] || bad "role $APP_USER does not exist"

others=$(q source -c "SELECT rolname FROM pg_roles WHERE rolcanlogin
  AND rolname NOT IN ('$APP_USER', '$REPL_USER', '$SOURCE_ADMIN_USER') AND rolname NOT LIKE 'pg\_%'")
[[ -z "$others" ]] || note "other login roles are not blocked at cutover: ${others//$'\n'/, }"

log "Target: $TARGET_HOST:$TARGET_PORT/$TARGET_DB"
tgt_ver=$(q target -c "SELECT current_setting('server_version_num')::int / 10000")
if ((tgt_ver >= src_ver)); then ok "PostgreSQL $tgt_ver"; else bad "PostgreSQL $tgt_ver is older than the source"; fi

if [[ "$(q target -c "SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()")" == t ]]; then
  ok "connection is encrypted (sslmode ${TARGET_SSLMODE:-verify-full})"; else bad "connection is not encrypted"; fi

if [[ "$(q target -c "SELECT pg_has_role('pg_create_subscription', 'USAGE') AND has_database_privilege(current_database(), 'CREATE')")" == t ]]; then
  ok "$TARGET_ADMIN_USER can create subscriptions"; else bad "$TARGET_ADMIN_USER cannot create subscriptions"; fi

twal=$(q target -c "SHOW wal_level")
if [[ "$twal" == logical ]]; then ok "wal_level = logical (needed for rollback)"; else bad "wal_level = $twal (set rds.logical_replication = 1, then reboot)"; fi

enc="SELECT pg_encoding_to_char(encoding) FROM pg_database WHERE datname = current_database()"
s=$(q source -c "$enc") t=$(q target -c "$enc")
if [[ "$s" == "$t" ]]; then ok "encoding $s on both sides"; else bad "encoding differs: $s and $t"; fi
coll="SELECT datcollate FROM pg_database WHERE datname = current_database()"
s=$(q source -c "$coll") t=$(q target -c "$coll")
[[ "$s" == "$t" ]] || note "collation differs ($s and $t): text sort order may change"

available=$(q target -c "SELECT name FROM pg_available_extensions")
missing=$(q source -c "SELECT extname FROM pg_extension" | grep -vxF "$available" || true)
empty "$missing" "all source extensions are available" "extensions missing on the target"

existing=$(q target -c "SELECT count(*) FROM ($USER_TABLES) t")
[[ "$existing" == 0 ]] || note "target already holds $existing tables (expected only when re-running)"

((fails == 0)) || die "$fails check(s) failed"
log "Preflight passed"
