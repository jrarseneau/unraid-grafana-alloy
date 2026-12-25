#!/bin/bash
# Run by /update.php after the settings form saved alloy.cfg.
# Validates the new settings, then restarts (or stops) Alloy accordingly.
. "${ALLOY_EMHTTP:-/usr/local/emhttp/plugins/alloy}/scripts/common.sh"
RC="$EMHTTP/scripts/rc.alloy"

cfg_load
strict=""; [ "$(cfg SERVICE)" = yes ] && strict=strict
if ! validate_cfg $strict; then
  echo "Settings saved but NOT applied - fix these first:"
  printf '  - %s\n' "${ERRORS[@]}"
  exit 1
fi

if [ "$(cfg SERVICE)" = yes ]; then
  "$RC" restart
else
  "$RC" stop
  echo "Alloy is disabled (it will not start with the array)."
fi
