#!/usr/bin/env bash
# Step 5b: force a Multi-AZ failover and measure how long writes stop.
# Needs: scripts/aws/up.sh -var multi_az=true, the tunnel, and a finished cutover.
PGCONNECT_TIMEOUT=3
source "$(dirname "$0")/../lib.sh"
[[ "${TARGET_MODE:-}" == aws ]] || die "this test needs TARGET_MODE=aws"
export AWS_PAGER=""
info() { aws rds describe-db-instances --db-instance-identifier "$DB_INSTANCE_ID" --query "DBInstances[0].$1" --output text | tr -d '\r'; }
write() { db target app -c "SET statement_timeout = '3s'" -c "SELECT shop.place_order()" >/dev/null 2>&1; }

[[ "$(info MultiAZ)" == True ]] || die "Multi-AZ is off; run: scripts/aws/up.sh -var multi_az=true"
[[ "$(info DBInstanceStatus)" == available ]] || die "the instance is still changing; wait until it is available"
write || die "the application cannot write to RDS"
az=$(info AvailabilityZone)
confirm "Force a failover away from $az?"

aws rds reboot-db-instance --db-instance-identifier "$DB_INSTANCE_ID" --force-failover >/dev/null
last=$(now_ms) longest=0 failed=0 end=$((SECONDS + 600)) quiet=0
# Writes may continue for a few seconds first, and may break more than once.
# Stop after 60 good seconds that follow at least one failure.
while ((SECONDS < end)); do
  if write; then
    t=$(now_ms) gap=$(($(now_ms) - last)); last=$t
    ((gap <= longest)) || longest=$gap
    ((failed == 0 || SECONDS - quiet < 60)) || break
  else failed=$((failed + 1)) quiet=$SECONDS; fi
  sleep 0.2
done
((failed > 0)) || die "no interruption was seen in 10 minutes; check the RDS events"
((SECONDS < end)) || die "writes were not stable again after 10 minutes"
aws rds wait db-instance-available --db-instance-identifier "$DB_INSTANCE_ID"
new=$(info AvailabilityZone)
[[ "$new" != "$az" ]] || die "still in $az; the failover did not happen"
printf 'Failover %s -> %s: writes stopped for %d ms (includes tunnel reconnects)\n' "$az" "$new" "$longest" | tee "$STATE_DIR/failover_test.txt"
log "Turn Multi-AZ off again to stop paying double: scripts/aws/up.sh"
