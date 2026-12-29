#!/usr/bin/env bash
# Two throwaway PostgreSQL servers on this machine. The source plays the
# company server. The target behaves like RDS: its admin is not a superuser and
# it only accepts TLS connections, checked against a certificate.
# Usage: cluster.sh up [scale] | destroy
# Needs initdb, pg_ctl, psql and openssl on PATH.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="${CLUSTER_NAME:-rehearsal}"
DIR="$ROOT/.local/$NAME"
SRC_PORT="${SRC_PORT:-55432}" TGT_PORT="${TGT_PORT:-55433}"
native() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
pw() { openssl rand -hex 16; }
super() { PGPASSWORD="$SUPER_PW" psql "host=127.0.0.1 port=$1 dbname=$2 user=postgres" -X -q -v ON_ERROR_STOP=1 "${@:3}"; }

stop() {
  local s
  for s in source target; do
    if [[ -f "$DIR/$s/postmaster.pid" ]]; then pg_ctl -D "$DIR/$s" stop -m immediate >/dev/null 2>&1 || true; fi
  done
}

configure() { # <side> <port>
  cat >> "$DIR/$1/postgresql.conf" <<CONF
port = $2
listen_addresses = '127.0.0.1'
unix_socket_directories = ''
wal_level = logical
shared_buffers = 64MB
max_wal_size = 512MB
CONF
}
start() { pg_ctl -D "$DIR/$1" -l "$DIR/$1.log" -w -t 60 start >/dev/null 2>&1 </dev/null || { tail -20 "$DIR/$1.log" >&2; exit 1; }; }

case "${1:-}" in
  up)
    [[ ! -e "$DIR" ]] || { echo "$DIR already exists; run: $0 destroy" >&2; exit 1; }
    mkdir -p "$DIR"
    SUPER_PW=$(pw) SOURCE_APP_PW=$(pw) APP_PW=$(pw) ADMIN_PW=$(pw)
    echo "$SUPER_PW" > "$DIR/super.pw"
    # initdb is slow on Windows, so run it once. --no-sync only skips the flush after creation.
    initdb --no-sync -D "$DIR/source" -U postgres -A scram-sha-256 --pwfile="$DIR/super.pw" -E UTF8 --locale=C >/dev/null
    cp -R "$DIR/source" "$DIR/target"
    configure source "$SRC_PORT"
    configure target "$TGT_PORT"

    # Same shape as RDS: the name in the certificate is not the address we dial.
    (cd "$DIR/target" && MSYS2_ARG_CONV_EXCL='*' openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=target.rds.test" \
      -addext "subjectAltName=DNS:target.rds.test" -keyout server.key -out server.crt 2>/dev/null && chmod 600 server.key)
    echo "ssl = on" >> "$DIR/target/postgresql.conf"
    printf 'hostssl all all 127.0.0.1/32 scram-sha-256\nhostssl replication all 127.0.0.1/32 scram-sha-256\n' > "$DIR/target/pg_hba.conf"
    start source; start target

    super "$SRC_PORT" postgres -c "CREATE DATABASE shop" -c "CREATE ROLE shop_app LOGIN PASSWORD '$SOURCE_APP_PW'"
    super "$SRC_PORT" shop -f "$(native "$ROOT/sql/source_schema.sql")"
    super "$SRC_PORT" shop -v scale="${2:-1}" -f "$(native "$ROOT/sql/seed.sql")"
    # What rds_superuser can do, and nothing more.
    super "$TGT_PORT" postgres \
      -c "CREATE ROLE dbadmin LOGIN CREATEDB CREATEROLE REPLICATION PASSWORD '$ADMIN_PW'" \
      -c "GRANT pg_create_subscription, pg_monitor, pg_signal_backend TO dbadmin WITH ADMIN OPTION" \
      -c "CREATE DATABASE shop OWNER dbadmin"

    cat > "$ROOT/.env.$NAME" <<ENV
TARGET_MODE=local
STATE_DIR="$ROOT/.state/$NAME"
SOURCE_HOST=127.0.0.1
SOURCE_PORT=$SRC_PORT
SOURCE_DB=shop
SOURCE_SSLMODE=prefer
SOURCE_ADMIN_USER=postgres
SOURCE_ADMIN_PASSWORD=$SUPER_PW
SOURCE_APP_PASSWORD=$SOURCE_APP_PW
SOURCE_HOST_FROM_TARGET=127.0.0.1
SOURCE_PORT_FROM_TARGET=$SRC_PORT
TARGET_HOST=target.rds.test
TARGET_HOSTADDR=127.0.0.1
TARGET_PORT=$TGT_PORT
TARGET_DB=shop
TARGET_SSLMODE=verify-full
TARGET_SSLROOTCERT="$(native "$DIR/target/server.crt")"
TARGET_ADMIN_USER=dbadmin
TARGET_ADMIN_PASSWORD=$ADMIN_PW
APP_USER=shop_app
APP_PASSWORD=$APP_PW
REPL_USER=migration_repl
REPL_PASSWORD=$(pw)
ENV
    echo "Ready. Use it with: export MIGRATION_ENV=\"$ROOT/.env.$NAME\"" ;;
  destroy)
    stop
    rm -rf "$DIR" "$ROOT/.state/$NAME" "$ROOT/.env.$NAME" ;;
  *) echo "usage: $0 up [scale] | destroy" >&2; exit 2 ;;
esac
