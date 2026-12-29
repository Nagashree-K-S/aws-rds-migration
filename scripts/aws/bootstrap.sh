#!/usr/bin/env bash
# Step 1: account safety. Creates the budget alert and the state bucket.
source "$(dirname "$0")/common.sh"
need aws terraform
dir="$ROOT/terraform/bootstrap"
[[ -f "$dir/terraform.tfvars" ]] || die "copy terraform.tfvars.example to terraform.tfvars in $dir and set your budget"

refuse_root
mfa=$(aws_text iam get-account-summary --query SummaryMap.AccountMFAEnabled)
[[ "$mfa" == 1 ]] || die "the root user has no MFA; turn it on in the console first"
keys=$(aws_text iam get-account-summary --query SummaryMap.AccountAccessKeysPresent)
[[ "$keys" == 0 ]] || die "the root user has access keys; delete them first"
log "Root user: MFA on, no access keys"

terraform -chdir="$dir" init -input=false >/dev/null
terraform -chdir="$dir" apply
terraform -chdir="$dir" output -raw backend_config > "$ROOT/terraform/rds/backend.hcl"
log "Done. Next: scripts/aws/up.sh"
