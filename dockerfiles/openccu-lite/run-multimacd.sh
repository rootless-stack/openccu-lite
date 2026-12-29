#!/bin/sh
# run-multimacd.sh — UART multiplexer (creates /dev/mmd_bidcos and /dev/mmd_hmip
# via /dev/eq3loop when BidCoS-RF and HmIP-RF share a radio module, or listens
# on Unix domain sockets under /var/run/mmd/ when MULTIMACD_UDS=1 / BMCOND_ARGS
# is set for eq3_char_loop-free operation).
set -eu

BMCOND_ARGS="${BMCOND_ARGS:-}"
if [ -n "$BMCOND_ARGS" ] && [ -z "${MULTIMACD_UDS:-}" ]; then
  MULTIMACD_UDS=1
fi
# shellcheck source=/dev/null
. /usr/libexec/openccu-lite/radio-helper.sh
if [ -n "$BMCOND_ARGS" ] && [ -z "$MULTIMACD_UDS" ]; then
  echo "bmcond on multimacd requires MULTIMACD_UDS=1" >&2
  exit 2
fi

if [ -z "${MULTIMACD_UDS}" ] && [ ! -e /run/occulite/radio/multimacd.enabled ]; then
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

# multimacd uses select()/FD_SET(); cap RLIMIT_NOFILE below FD_SETSIZE (1024).
# shellcheck disable=SC3045
ulimit -n 1000 2>/dev/null || true

if [ -n "${MULTIMACD_UDS}" ]; then
  mkdir -p /var/run/mmd /var/status
  grep -qx 'Loop Master Device = unix:/var/run/mmd' /var/etc/multimacd.conf || {
    echo "Expected a UDS radio plan. Check the radio-init drop-in." >&2
    exit 1
  }
  rm -f /var/status/multimacd.status /var/run/mmd/mmd_bidcos.sock /var/run/mmd/mmd_hmip.sock
  COPRO_DEV=/dev/raw-uart
  if [ -n "$BMCOND_ARGS" ]; then
    start_bmcond
    COPRO_DEV=/tmp/radio/bmcond-uart
  else
    [ -c "$COPRO_DEV" ] || { echo "Missing $COPRO_DEV" >&2; exit 1; }
    echo "$$" >/tmp/radio/daemon.pid
  fi
  sed -i "s|^Coprocessor Device Path = .*|Coprocessor Device Path = $COPRO_DEV|" /var/etc/multimacd.conf
  run_radio /bin/multimacd -f /var/etc/multimacd.conf -l "$LOGLEVEL" -c
fi

if [ ! -c /dev/eq3loop ]; then
  echo "ERROR: /dev/eq3loop missing (load eq3_char_loop kernel module on host)" >&2
  exit 1
fi
if [ ! -r /var/etc/multimacd.conf ]; then
  echo "ERROR: /var/etc/multimacd.conf missing (openccu-radio-init did not run)" >&2
  exit 1
fi

exec /bin/multimacd -f /var/etc/multimacd.conf -l "${LOGLEVEL}" -c
