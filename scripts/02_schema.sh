#!/usr/bin/env bash
# Create the roles on the target, then copy the schema without data.
source "$(dirname "$0")/lib.sh"
need pg_dump pg_restore

[[ "$(q target -c "SELECT count(*) FROM ($USER_TABLES) t")" == 0 ]] || die "target already has tables; start from an empty database"

log "Creating $APP_USER on the target (login stays blocked until cutover)"
APP_PASSWORD="$APP_PASSWORD" q target -v u="$APP_USER" <<'SQL'
\getenv p APP_PASSWORD
SELECT format('CREATE ROLE %I', :'u') WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'u')
\gexec
ALTER ROLE :"u" NOLOGIN PASSWORD :'p';
SQL

dump="$STATE_DIR/schema.dump" toc="$STATE_DIR/schema.toc"
log "Dumping schema"
PGPASSWORD="$SOURCE_ADMIN_PASSWORD" pg_dump -d "$CONN_SOURCE user=$SOURCE_ADMIN_USER" \
  --schema-only --format=custom --no-owner --no-publications --no-subscriptions --file="$dump"

# Extension comments need the extension's owner, which on RDS is rdsadmin.
# Default privileges name the source's owner role, which does not exist here.
pg_restore --list "$dump" | tr -d '\r' > "$toc.full"
grep -vE ' COMMENT - EXTENSION | DEFAULT ACL ' "$toc.full" > "$toc"
if grep -q ' DEFAULT ACL ' "$toc.full"; then warn "default privileges were not copied; re-create them on the target if needed"; fi

log "Restoring schema"
PGPASSWORD="$TARGET_ADMIN_PASSWORD" pg_restore -d "$CONN_TARGET user=$TARGET_ADMIN_USER" \
  --no-owner --single-transaction --exit-on-error --use-list="$toc" "$dump"
log "Schema copied: $(q target -c "SELECT count(*) FROM ($USER_TABLES) t") tables"
