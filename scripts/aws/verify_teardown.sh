#!/usr/bin/env bash
# List anything from this project that still exists and could cost money.
source "$(dirname "$0")/common.sh"
need aws
if [[ -s "$AWS_ENV" ]]; then load_aws_env; fi
project="${PROJECT:-rds-migration}"
export AWS_REGION="${AWS_REGION:-ap-south-1}"
found=0
none() { # <description> <aws arguments...>   the query must return identifiers
  local what=$1 out; shift
  # A failed call must never look like "nothing found".
  out=$(aws_text "$@") || die "could not check: $what"
  if [[ -z "$out" || "$out" == None ]]; then printf '  none  %s\n' "$what"; else printf '  LEFT  %s: %s\n' "$what" "$out"; found=1; fi
}
tag="Name=tag:Project,Values=$project"
log "Checking $AWS_REGION for anything left of '$project'"
none "RDS instances"      rds describe-db-instances --query "DBInstances[?starts_with(DBInstanceIdentifier, '$project')].DBInstanceIdentifier"
none "RDS snapshots"      rds describe-db-snapshots --query "DBSnapshots[?starts_with(DBInstanceIdentifier, '$project')].DBSnapshotIdentifier"
none "retained backups"   rds describe-db-instance-automated-backups --query "DBInstanceAutomatedBackups[?starts_with(DBInstanceIdentifier, '$project')].DBInstanceIdentifier"
none "EC2 instances"      ec2 describe-instances --filters "$tag" "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'Reservations[].Instances[].InstanceId'
none "disks"              ec2 describe-volumes --filters "$tag" --query 'Volumes[].VolumeId'
none "Elastic IPs (any)"  ec2 describe-addresses --query 'Addresses[].PublicIp'
none "NAT gateways (any)" ec2 describe-nat-gateways --filter "Name=state,Values=pending,available" --query 'NatGateways[].NatGatewayId'
none "VPCs"               ec2 describe-vpcs --filters "$tag" --query 'Vpcs[].VpcId'
none "application secret" secretsmanager list-secrets --query "SecretList[?starts_with(Name, '$project')].Name"
none "log groups"         logs describe-log-groups --log-group-name-prefix "/aws/rds/instance/$project" --query 'logGroups[].logGroupName'
none "alarms"             cloudwatch describe-alarms --alarm-name-prefix "$project" --query 'MetricAlarms[].AlarmName'
if [[ -n "${MASTER_SECRET_ARN:-}" ]]; then
  none "master secret"    secretsmanager list-secrets --query "SecretList[?ARN=='$MASTER_SECRET_ARN'].Name"
fi
((found == 0)) || die "some resources are left, see above (backups can take a few minutes to disappear; run this again)"
log "Nothing is left"
