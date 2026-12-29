#!/usr/bin/env bash
# Shared by the AWS scripts that do not talk to a database. Source, do not run.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STATE_DIR="$ROOT/.state"
AWS_ENV="$STATE_DIR/aws.env"
mkdir -p "$STATE_DIR"
export AWS_PAGER=""
export MSYS2_ARG_CONV_EXCL="/aws/"   # Git Bash must not turn log group names into Windows paths

log()  { printf '%s  %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '%s  WARN  %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die()  { printf '%s  ERROR %s\n' "$(date +%H:%M:%S)" "$*" >&2; exit 1; }
need() { local c; for c in "$@"; do command -v "$c" >/dev/null || die "'$c' is not on PATH (see README, Prerequisites)"; done; }
confirm() {
  [[ "${ASSUME_YES:-0}" == 1 ]] && return 0
  local reply
  read -r -p "$1 Type 'yes' to continue: " reply
  [[ "$reply" == yes ]] || die "cancelled"
}
aws_text() { aws "$@" --output text | tr -d '\r'; }
load_aws_env() {
  [[ -s "$AWS_ENV" ]] || die "no $AWS_ENV; run scripts/aws/up.sh first"
  # shellcheck disable=SC1090
  source "$AWS_ENV"
}
refuse_root() {
  local arn; arn=$(aws_text sts get-caller-identity --query Arn) || die "AWS credentials do not work"
  [[ "$arn" != *:root ]] || die "you are signed in as the root user; use an IAM Identity Center or IAM user"
  log "AWS identity: $arn"
}
