#!/usr/bin/env bash
# Move the application from the source to RDS. Options: --yes, --counts-only
exec "$(dirname "$0")/switchover.sh" cutover "$@"
