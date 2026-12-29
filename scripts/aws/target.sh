#!/usr/bin/env bash
# shellcheck disable=SC2034  # lib.sh uses these variables
# Sourced by lib.sh when TARGET_MODE=aws. Fills in TARGET_* and APP_PASSWORD.
# Passwords stay in memory: they are read from Secrets Manager on every run.
[[ -s "$STATE_DIR/aws.env" ]] || die "no $STATE_DIR/aws.env; run scripts/aws/up.sh first"
# shellcheck disable=SC1091
source "$STATE_DIR/aws.env"
need aws jq

secret() { aws secretsmanager get-secret-value --secret-id "$1" --query SecretString --output text | jq -r "$2" | tr -d '\r'; }

# TARGET_OVERRIDE_* lets restore_drill.sh point at the restored copy.
TARGET_HOST="${TARGET_OVERRIDE_HOST:-$DB_ENDPOINT}"
TARGET_HOSTADDR=127.0.0.1
TARGET_PORT="${TARGET_OVERRIDE_PORT:-${TUNNEL_PORT:-15432}}"
TARGET_DB=$DB_NAME
TARGET_SSLMODE=verify-full
TARGET_SSLROOTCERT="$STATE_DIR/rds-ca.pem"
if command -v cygpath >/dev/null; then TARGET_SSLROOTCERT=$(cygpath -m "$TARGET_SSLROOTCERT"); fi
TARGET_ADMIN_USER=$(secret "$MASTER_SECRET_ARN" .username)
TARGET_ADMIN_PASSWORD=$(secret "$MASTER_SECRET_ARN" .password)
APP_PASSWORD=$(secret "$APP_SECRET_ARN" .password)

# RDS dials the relay; the tunnel carries it to the source.
SOURCE_HOST_FROM_TARGET=$RELAY_IP
SOURCE_PORT_FROM_TARGET=$RELAY_PORT
