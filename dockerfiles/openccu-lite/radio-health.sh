#!/bin/sh
# Dual mode only. Probe the transport without taking a radio client slot.
set -eu
case "$1" in
  bmcond)
    # A stale filesystem socket is insufficient. A single listening port
    # can serve its client while the other one is still starting.
    for socket in /var/bmcond/mmd_bidcos.sock /var/bmcond/mmd_hmip.sock; do
      [ -S "$socket" ] || continue
      # Linux /proc/net/unix fields: SO_ACCEPTCON, SOCK_STREAM, path.
      if awk -v path="$socket" '
        $4 == "00010000" && $5 == "0001" && $8 == path { found=1 }
        END { exit !found }
      ' /proc/net/unix; then exit 0; fi
    done
    exit 1 ;;
  rfd) port=mmd_bidcos ;;
  hmipserver) port=mmd_hmip ;;
  *) exit 2 ;;
esac
# Intentionally idle clients must survive until the planner releases them.
if [ -e /tmp/radio/waiting ] && [ -e /run/occulite/radio/bmcond.pending ]; then
  exit 0
fi
pid=$(cat /tmp/radio/daemon.pid)
helper=$(cat /tmp/radio/helper.pid)
kill -0 "$pid"
kill -0 "$helper"
test "$(cat "/tmp/radio/$port.connected")" = "$helper"
# Status files live on shared /var and may survive a container restart.
case "$1" in
  rfd) test "$(cat /var/status/rfd.status)" = "$pid" ;;
  hmipserver) test -e /var/status/HMServerStarted ;;
esac
