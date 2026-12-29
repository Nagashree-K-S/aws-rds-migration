#!/usr/bin/env bash
# Prove, against the live account, that the internet cannot reach the database.
source "$(dirname "$0")/common.sh"
need aws curl
load_aws_env
fails=0
check() { # <description> <actual> <expected>
  if [[ "$2" == "$3" ]]; then printf '  ok    %s\n' "$1"; else printf '  FAIL  %s: got "%s", expected "%s"\n' "$1" "$2" "$3"; fails=$((fails + 1)); fi
}
rds() { aws_text rds describe-db-instances --db-instance-identifier "$DB_INSTANCE_ID" --query "DBInstances[0].$1"; }

check "not publicly accessible" "$(rds PubliclyAccessible)" False
check "storage is encrypted" "$(rds StorageEncrypted)" True

# Asking per subnet also catches subnets that fell back to the main route table.
for subnet in $(rds 'DBSubnetGroup.Subnets[].SubnetIdentifier'); do
  check "$subnet has one route table of its own" \
    "$(aws_text ec2 describe-route-tables --filters "Name=association.subnet-id,Values=$subnet" --query 'length(RouteTables)')" 1
  # The local route always exists, so one route means no way in or out.
  check "$subnet only has the local route" \
    "$(aws_text ec2 describe-route-tables --filters "Name=association.subnet-id,Values=$subnet" --query 'length(RouteTables[].Routes[])')" 1
done
for sg in $(rds 'VpcSecurityGroups[].VpcSecurityGroupId'); do
  check "$sg allows no address ranges in" \
    "$(aws_text ec2 describe-security-group-rules --filters "Name=group-id,Values=$sg" \
      --query 'length(SecurityGroupRules[?!IsEgress && (CidrIpv4 || CidrIpv6 || PrefixListId)])')" 0
done

# And simply try it from here. curl exits 28 on a timeout and 6 or 7 when it cannot connect.
rc=0; curl -s --connect-timeout 8 "telnet://$DB_ENDPOINT:5432" </dev/null >/dev/null 2>&1 || rc=$?
check "direct connection from this machine fails" "$([[ $rc =~ ^(6|7|28)$ ]] && echo refused || echo "connected (curl exit $rc)")" refused

((fails == 0)) || die "$fails check(s) failed"
log "The database is private"
