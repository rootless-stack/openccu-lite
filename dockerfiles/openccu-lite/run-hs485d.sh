#!/bin/sh
# run-hs485d.sh — BidCoS-Wired (RS485) interface daemon via HMW-LGW-O-DR-GS-EU.
set -eu

if [ ! -e /run/occulite/radio/hs485d.enabled ]; then
  echo "openccu-hs485d: disabled by radio plan"
  exit 0
fi

mkdir -p /run/hs485d/run /run/hs485d/log /var/log
/usr/bin/occulited radio prep hs485d

if [ -r /run/occulite/radio/hs485d.env ]; then
  while IFS='=' read -r k v; do
    case "$k" in
      LOGLEVEL_HS485D) LOGLEVEL_HS485D="$v" ;;
    esac
  done </run/occulite/radio/hs485d.env
fi

LOGLEVEL="${LOGLEVEL_HS485D:-5}"

# hs485dLoader daemonizes itself and spawns hs485d; keep container foregrounded
# and forward SIGTERM/SIGINT cleanly.
/bin/hs485dLoader -l "${LOGLEVEL}" -dw /var/etc/hs485d.conf

# shellcheck disable=SC2329
cleanup() {
  pkill -TERM -x hs485d 2>/dev/null || true
  pkill -TERM -x hs485dLoader 2>/dev/null || true
  exit 0
}
trap cleanup TERM INT

while pgrep -x hs485d >/dev/null 2>&1 || pgrep -x hs485dLoader >/dev/null 2>&1; do
  sleep 2 &
  wait $! || true
done
echo "openccu-hs485d: hs485d exited" >&2
exit 1
