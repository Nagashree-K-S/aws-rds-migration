#!/usr/bin/env bash
# Step 2: create or change the AWS environment. Charges start here.
# Extra arguments go to "terraform plan", e.g.: up.sh -var multi_az=true
source "$(dirname "$0")/common.sh"
need aws terraform curl
dir="$ROOT/terraform/rds"
[[ -f "$dir/backend.hcl" ]] || die "run scripts/aws/bootstrap.sh first"
[[ -f "$dir/terraform.tfvars" ]] || die "copy terraform.tfvars.example to terraform.tfvars in $dir"
refuse_root

terraform -chdir="$dir" init -input=false -backend-config=backend.hcl >/dev/null
terraform -chdir="$dir" plan -input=false -out=up.tfplan "$@"
trap 'rm -f "$dir/up.tfplan"' EXIT
confirm "Create or change these resources? They cost money until scripts/aws/teardown.sh runs (docs/cost.md)."
terraform -chdir="$dir" apply -input=false up.tfplan

terraform -chdir="$dir" output -raw scripts_env > "$AWS_ENV"
curl -fsS -o "$STATE_DIR/rds-ca.pem" https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
log "Ready. Next: scripts/aws/verify_private.sh, then scripts/aws/tunnel.sh in a second terminal"
