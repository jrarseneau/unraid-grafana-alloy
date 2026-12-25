#!/bin/bash
# Run by /update.php after the settings form saved grafana-alloy.cfg.
# Validates the new settings, then restarts (or stops) Alloy accordingly.
. "${ALLOY_EMHTTP:-/usr/local/emhttp/plugins/grafana-alloy}/scripts/common.sh"
RC="$EMHTTP/scripts/rc.grafana-alloy"

cfg_load
strict=""; [ "$(cfg SERVICE)" = yes ] && strict=strict
if ! validate_cfg $strict; then
  echo "Settings saved but NOT applied - fix these first:"
  printf '  - %s\n' "${ERRORS[@]}"
  exit 1
fi

manage_cron

if [ "$(cfg SERVICE)" = yes ]; then
  "$RC" restart
else
  "$RC" stop
  echo "Alloy is disabled (it will not start with the array)."
fi
