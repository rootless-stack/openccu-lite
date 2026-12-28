#!/bin/sh
# run-rfd.sh — BidCoS-RF interface daemon (local radio via /dev/mmd_bidcos,
# HM-CFG-USB-2 via libusb, and/or BidCoS LAN gateways HM-LGW-O-TW-W-EU).
set -eu

if [ ! -e /run/occulite/radio/rfd.enabled ]; then
  echo "openccu-rfd: disabled by radio plan"
  exit 0
fi

/usr/bin/occulited radio prep rfd

if [ -r /run/occulite/radio/rfd.env ]; then
  while IFS='=' read -r k v; do
    case "$k" in
      LOGLEVEL_RFD) LOGLEVEL_RFD="$v" ;;
    esac
  done </run/occulite/radio/rfd.env
fi

LOGLEVEL="${LOGLEVEL_RFD:-5}"

exec /bin/rfd -f /var/etc/rfd.conf -l "${LOGLEVEL}" -c
