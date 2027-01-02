#!/bin/sh
# run-rfd.sh — BidCoS-RF interface daemon (local radio via /dev/mmd_bidcos,
# HM-CFG-USB-2 via libusb, BidCoS LAN gateways, or bmcond UDS bridge when
# BMCOND_DUAL=1).
set -eu

# shellcheck source=/dev/null
. /usr/libexec/openccu-lite/radio-helper.sh

if [ -z "${BMCOND_DUAL}" ] && [ ! -e /run/occulite/radio/rfd.enabled ]; then
  echo "openccu-rfd: disabled by radio plan"
  exit 0
fi

wait_for_radio

if [ -r /run/occulite/radio/rfd.env ]; then
  while IFS='=' read -r k v; do
    case "$k" in
      LOGLEVEL_RFD) LOGLEVEL_RFD="$v" ;;
    esac
  done </run/occulite/radio/rfd.env
fi

LOGLEVEL="${LOGLEVEL_RFD:-5}"

if [ -n "${BMCOND_DUAL}" ]; then
  rm -f /var/status/rfd.status
  start_bridge mmd_bidcos
fi

/usr/bin/occulited radio prep rfd
if [ -n "$BMCOND_DUAL" ]; then
  # Refuse a stale or mismatched radio plan before starting rfd.
  grep -qx 'ComPortFile = /tmp/radio/mmd_bidcos' /var/etc/rfd.conf || {
    echo "No local BidCos interface in UDS radio plan" >&2
    exit 1
  }
fi
run_radio /bin/rfd -f /var/etc/rfd.conf -l "$LOGLEVEL" -c
