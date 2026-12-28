#!/bin/sh
set -eu
echo "openccu-lite: restart requested (restart the stack to apply staged backup restore or factory reset)" >&2
if [ "${OCCULITE_EXIT_ON_REBOOT:-0}" = "1" ]; then
  kill -TERM 1 2>/dev/null || true
fi
exit 0
