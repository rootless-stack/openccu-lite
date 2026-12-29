#!/bin/sh
# Status files live on shared /var and may survive a container restart.
set -eu
pid=$(cat /tmp/radio-daemon.pid)
kill -0 "$pid"
if [ -f /tmp/radio-helper.pid ]; then
  kill -0 "$(cat /tmp/radio-helper.pid)"
fi
case "$1" in
  multimacd)
    test -S /var/run/mmd/mmd_bidcos.sock
    test -S /var/run/mmd/mmd_hmip.sock
    test "$(cat /var/status/multimacd.status)" = "$pid" ;;
  rfd) test "$(cat /var/status/rfd.status)" = "$pid" ;;
  hmipserver) test -e /var/status/HMServerStarted ;;
  *) exit 2 ;;
esac
