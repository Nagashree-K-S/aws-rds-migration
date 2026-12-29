#!/usr/bin/env bash
# Keep this running in its own terminal during the migration.
#   127.0.0.1:15432 here     -> RDS
#   relay port 5433 in AWS   -> the source database here
# SSH runs inside a Systems Manager session, so no port is open to the internet.
# Usage: tunnel.sh                         both directions; reconnects by itself
#        tunnel.sh <rds-endpoint> <port>   outbound only, for restore_drill.sh
source "$(dirname "$0")/common.sh"
need aws ssh ssh-keygen session-manager-plugin
load_aws_env
[[ -n "$RELAY_ID" ]] || die "there is no relay (relay_enabled = false)"

if [[ $# == 2 ]]; then
  forwards=(-L "127.0.0.1:$2:$1:5432")
else
  # Read only the source address; lib.sh would also fetch passwords.
  # shellcheck disable=SC1090
  src=$(source "${MIGRATION_ENV:-$ROOT/.env}"; echo "$SOURCE_HOST:$SOURCE_PORT")
  # shellcheck disable=SC2153  # RELAY_IP comes from aws.env
  forwards=(-L "127.0.0.1:${TUNNEL_PORT:-15432}:$DB_ENDPOINT:5432" -R "$RELAY_IP:$RELAY_PORT:$src")
fi

keys=$(mktemp -d)
ssh_pid=""
trap '[[ -z "$ssh_pid" ]] || kill "$ssh_pid" 2>/dev/null; rm -rf "$keys"' EXIT
trap 'exit 0' INT TERM
ssh-keygen -q -t ed25519 -N '' -f "$keys/key"

while :; do
  # EC2 Instance Connect accepts this key for 60 seconds, once per connection.
  if aws ec2-instance-connect send-ssh-public-key --instance-id "$RELAY_ID" --instance-os-user ec2-user \
       --ssh-public-key "$(cat "$keys/key.pub")" >/dev/null; then
    log "Connecting (Ctrl+C to stop)"
    ssh -N -i "$keys/key" -o IdentitiesOnly=yes -o ExitOnForwardFailure=yes \
      -o ServerAliveInterval=15 -o ServerAliveCountMax=3 \
      -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$keys/known_hosts" \
      -o ProxyCommand="aws ssm start-session --region $AWS_REGION --target %h --document-name AWS-StartSSHSession --parameters portNumber=%p" \
      "${forwards[@]}" "ec2-user@$RELAY_ID" &
    ssh_pid=$!   # in the background, so that a kill is handled at once
    wait "$ssh_pid" || true
  fi
  warn "Tunnel is down; trying again in 3s. Replication continues where it stopped."
  sleep 3
done
