#!/usr/bin/env bash
# Step 6: delete everything this project created in AWS, then check.
# Usage: teardown.sh [--all] [--yes]   --all also removes the budget and state bucket
source "$(dirname "$0")/common.sh"
need aws terraform
all=0
for arg in "$@"; do
  case "$arg" in --all) all=1 ;; --yes) ASSUME_YES=1 ;; *) die "unknown option $arg" ;; esac
done
dir="$ROOT/terraform/rds"
[[ -f "$dir/backend.hcl" ]] || die "no backend.hcl; nothing was created from this folder"
refuse_root
if [[ -s "$AWS_ENV" ]]; then load_aws_env; fi

if [[ "$(cat "$STATE_DIR/active_endpoint" 2>/dev/null)" == target ]]; then
  warn "The application is using RDS. Data written since cutover exists only there, unless reverse replication is running."
  warn "To keep it, run scripts/rollback.sh first."
fi
confirm "PERMANENTLY DELETE the RDS database, its backups and its network?"

# A subscription that points at a deleted database keeps retrying forever.
if [[ -f "${MIGRATION_ENV:-$ROOT/.env}" ]]; then
  (source "$ROOT/scripts/lib.sh"; drop_subscription reverse && drop_subscription forward) ||
    warn "could not remove replication; see 'Teardown without a tunnel' in docs/runbook.md"
fi

if [[ -n "${DB_INSTANCE_ID:-}" ]] && aws rds describe-db-instances --db-instance-identifier "$DB_INSTANCE_ID" >/dev/null 2>&1; then
  aws rds modify-db-instance --db-instance-identifier "$DB_INSTANCE_ID" --no-deletion-protection --apply-immediately >/dev/null
  aws rds wait db-instance-available --db-instance-identifier "$DB_INSTANCE_ID"
  for s in $(aws_text rds describe-db-snapshots --db-instance-identifier "$DB_INSTANCE_ID" --snapshot-type manual --query 'DBSnapshots[].DBSnapshotIdentifier'); do
    log "Deleting snapshot $s"
    aws rds delete-db-snapshot --db-snapshot-identifier "$s" >/dev/null
  done
fi

terraform -chdir="$dir" init -input=false -backend-config=backend.hcl >/dev/null
terraform -chdir="$dir" destroy -input=false -auto-approve
"$ROOT/scripts/aws/verify_teardown.sh"

if ((all)); then
  terraform -chdir="$ROOT/terraform/bootstrap" destroy
  rm -f "$dir/backend.hcl"
  warn "The budget alert is gone. Look at Billing once more in 24 hours; charges appear late."
fi
rm -f "$AWS_ENV" "$STATE_DIR/active_endpoint"
