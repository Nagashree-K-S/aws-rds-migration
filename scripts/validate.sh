#!/usr/bin/env bash
# Compare source and target: schema objects, row counts and content checksums.
# Usage: validate.sh [--counts-only]
#        validate.sh --save-target <file>   (only write the fingerprint of the target)
# While the application is writing, the two sides are never read at the same
# instant, so differences are expected. Cutover runs this with writes stopped.
source "$(dirname "$0")/lib.sh"

# md5 of each row's text, summed as numbers, so row order does not matter and
# duplicate rows still count.
sum="coalesce(sum(('x' || left(md5(t::text), 16))::bit(64)::bigint::numeric), 0)"
[[ "${1:-}" == --counts-only ]] && sum="'-'"

# Same text form on both sides, whatever the server defaults are.
export PGOPTIONS="-c datestyle=ISO -c timezone=UTC -c intervalstyle=postgres -c extra_float_digits=3 -c bytea_output=hex"

objects="SELECT 'objects/' || kind || ' ' || count(*) FROM (
    SELECT 'relation-' || c.relkind::text AS kind, c.oid, 'pg_class'::regclass AS cls, c.relnamespace AS ns FROM pg_class c
    UNION ALL SELECT 'function', oid, 'pg_proc'::regclass, pronamespace FROM pg_proc
    UNION ALL SELECT 'constraint-' || contype::text, oid, 'pg_constraint'::regclass, connamespace FROM pg_constraint
    UNION ALL SELECT 'trigger', t.oid, 'pg_trigger'::regclass, c.relnamespace FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid WHERE NOT tgisinternal
  ) o JOIN pg_namespace n ON n.oid = o.ns
  WHERE n.nspname NOT IN ('pg_catalog', 'information_schema') AND n.nspname NOT LIKE 'pg\_%'
    AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = o.cls AND d.objid = o.oid AND d.deptype = 'e')
  GROUP BY kind"

fingerprint() { # <side>
  q "$1" <<SQL
$objects;
SELECT format('SELECT %L || '' rows='' || count(*) || '' checksum='' || %s FROM %I.%I t',
              nspname || '.' || relname, \$x\$$sum\$x\$, nspname, relname)
FROM ($USER_TABLES) u ORDER BY nspname, relname
\gexec
SQL
}

if [[ "${1:-}" == --save-target ]]; then
  fingerprint target | LC_ALL=C sort > "$2"
  grep -q " rows=" "$2" || die "found no tables"
  exit 0
fi

a="$STATE_DIR/fingerprint.source" b="$STATE_DIR/fingerprint.target"
fingerprint source > "$a.raw" & pid=$!
fingerprint target > "$b.raw" || { wait "$pid" || true; die "could not read the target"; }
wait "$pid" || die "could not read the source"
LC_ALL=C sort "$a.raw" > "$a"; LC_ALL=C sort "$b.raw" > "$b"
rm -f "$a.raw" "$b.raw"

tables=$(grep -c ' rows=' "$a" || true)
((tables > 0)) || die "found no tables to compare"
if ! diff -u "$a" "$b"; then die "source and target differ"; fi
log "Match: $tables tables, $(sed -n 's/.* rows=\([0-9]*\) .*/\1/p' "$a" | awk '{s += $1} END {print s}') rows, all schema objects"
