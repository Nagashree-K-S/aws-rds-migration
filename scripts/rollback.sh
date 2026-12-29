#!/usr/bin/env bash
# Return the application to the source, keeping everything written since cutover.
exec "$(dirname "$0")/switchover.sh" rollback "$@"
