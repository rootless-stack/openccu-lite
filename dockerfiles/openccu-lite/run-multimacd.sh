#!/bin/sh
# run-multimacd.sh — UART multiplexer (creates /dev/mmd_bidcos and /dev/mmd_hmip
# via /dev/eq3loop when BidCoS-RF and HmIP-RF share a radio module, or when
# BidCoS-RF / HM-MOD-RPI-PCB requires multimacd).
set -eu

if [ ! -e /run/occulite/radio/multimacd.enabled ]; then
  echo "openccu-multimacd: disabled by radio plan"
  exit 0
fi

if [ -r /run/occulite/radio/multimacd.env ]; then
  while IFS='=' read -r k v; do
    case "$k" in
      MULTIMACD_LOGLEVEL) MULTIMACD_LOGLEVEL="$v" ;;
    esac
  done </run/occulite/radio/multimacd.env
fi

LOGLEVEL="${MULTIMACD_LOGLEVEL:-2}"

if [ ! -c /dev/eq3loop ]; then
  echo "ERROR: /dev/eq3loop missing (load eq3_char_loop kernel module on host)" >&2
  exit 1
fi
if [ ! -r /var/etc/multimacd.conf ]; then
  echo "ERROR: /var/etc/multimacd.conf missing (openccu-radio-init did not run)" >&2
  exit 1
fi

# multimacd uses select()/FD_SET(); cap RLIMIT_NOFILE below FD_SETSIZE (1024).
# shellcheck disable=SC3045
ulimit -n 1000 2>/dev/null || true

exec /bin/multimacd -f /var/etc/multimacd.conf -l "${LOGLEVEL}" -c
