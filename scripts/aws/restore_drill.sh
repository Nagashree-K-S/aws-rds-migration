#!/usr/bin/env bash
# Step 5a: prove a backup works. Snapshot, restore to a new instance, compare
# every row, report the time it took, then delete the copy and the snapshot.
# Stop the application first: the comparison needs data that is not changing.
source "$(dirname "$0")/../lib.sh"
[[ "${TARGET_MODE:-}" == aws ]] || die "this drill needs TARGET_MODE=aws"
export AWS_PAGER=""
port=15433
name="$DB_INSTANCE_ID-drill-$(date +%Y%m%d%H%M%S)"
confirm "This creates a second RDS instance ($DB_CLASS) for about 30 minutes."

tunnel_pid=""
cleanup() {
  local rc=$?
  set +e
  [[ -z "$tunnel_pid" ]] || kill "$tunnel_pid" 2>/dev/null
  log "Deleting the restored copy and the snapshot"
  if aws rds describe-db-instances --db-instance-identifier "$name" >/dev/null 2>&1; then
    if ! { aws rds delete-db-instance --db-instance-identifier "$name" --skip-final-snapshot --delete-automated-backups >/dev/null &&
           aws rds wait db-instance-deleted --db-instance-identifier "$name"; }; then warn "CHECK BY HAND: instance $name may still exist"; rc=1; fi
  fi
  if aws rds describe-db-snapshots --db-snapshot-identifier "$name" >/dev/null 2>&1; then
    aws rds wait db-snapshot-available --db-snapshot-identifier "$name"
    aws rds delete-db-snapshot --db-snapshot-identifier "$name" >/dev/null || { warn "CHECK BY HAND: snapshot $name may still exist"; rc=1; }
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

before="$STATE_DIR/drill.before" after="$STATE_DIR/drill.after" restored="$STATE_DIR/drill.restored"
"$ROOT/scripts/validate.sh" --save-target "$before"
log "Taking snapshot $name"
aws rds create-db-snapshot --db-instance-identifier "$DB_INSTANCE_ID" --db-snapshot-identifier "$name" >/dev/null
aws rds wait db-snapshot-available --db-snapshot-identifier "$name"
"$ROOT/scripts/validate.sh" --save-target "$after"
cmp -s "$before" "$after" || die "data changed during the snapshot; stop the application and run the drill again"

log "Restoring"
start=$SECONDS
aws rds restore-db-instance-from-db-snapshot --db-instance-identifier "$name" --db-snapshot-identifier "$name" \
  --db-instance-class "$DB_CLASS" --db-subnet-group-name "$DB_SUBNET_GROUP" --vpc-security-group-ids "$DB_SECURITY_GROUP" \
  --db-parameter-group-name "$DB_PARAMETER_GROUP" --no-publicly-accessible --no-multi-az --no-deletion-protection >/dev/null
aws rds wait db-instance-available --db-instance-identifier "$name"
endpoint=$(aws rds describe-db-instances --db-instance-identifier "$name" --query 'DBInstances[0].Endpoint.Address' --output text | tr -d '\r')

"$ROOT/scripts/aws/tunnel.sh" "$endpoint" "$port" & tunnel_pid=$!
# The copy has the passwords that were in the snapshot, so the live secret works.
export TARGET_OVERRIDE_HOST=$endpoint TARGET_OVERRIDE_PORT=$port
ready=0
for _ in {1..30}; do
  if (source "$ROOT/scripts/lib.sh"; q target -c "SELECT 1") >/dev/null 2>&1; then ready=1; break; fi
  sleep 5
done
((ready)) || die "could not connect to the restored copy"
rto=$((SECONDS - start))

"$ROOT/scripts/validate.sh" --save-target "$restored"
diff -u "$before" "$restored" || die "the restored data differs"
printf 'Restore drill %s: usable after %d min %d s, all rows match\n' "$name" $((rto / 60)) $((rto % 60)) | tee "$STATE_DIR/restore_drill.txt"
