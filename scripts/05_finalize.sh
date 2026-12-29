#!/usr/bin/env bash
# End the rollback window: remove replication and the replication role.
source "$(dirname "$0")/lib.sh"
[[ "${1:-}" == --yes ]] && ASSUME_YES=1
[[ "$(cat "$ACTIVE_FILE" 2>/dev/null)" == target ]] || die "the application is not on the target; nothing to finalize"
confirm "This removes reverse replication. Rolling back without data loss will no longer be possible."

drop_subscription forward
drop_subscription reverse
for side in source target; do
  q "$side" -v u="$REPL_USER" <<'SQL'
SET client_min_messages = warning;
DROP PUBLICATION IF EXISTS mig_pub, mig_rev_pub;
DROP ROLE IF EXISTS :"u";
SQL
  slots=$(q "$side" -c "SELECT count(*) FROM pg_replication_slots WHERE slot_name IN ('mig_sub', 'mig_rev_sub')")
  [[ "$slots" == 0 ]] || die "$slots replication slot(s) left on the $side side"
done
log "Finished. $APP_USER still cannot log in on the source."
