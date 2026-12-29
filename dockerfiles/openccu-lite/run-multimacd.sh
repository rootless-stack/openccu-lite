#!/bin/sh
# run-multimacd.sh — UART multiplexer (creates /dev/mmd_bidcos and /dev/mmd_hmip
# via /dev/eq3loop when BidCoS-RF and HmIP-RF share a radio module, or listens
# on Unix domain sockets under /var/run/mmd/ when MULTIMACD_UDS=1 / BMCOND_ARGS
# is set for eq3_char_loop-free operation).
set -eu

BMCOND_ARGS="${BMCOND_ARGS:-}"
MULTIMACD_UDS="${MULTIMACD_UDS:-}"
if [ -n "${BMCOND_ARGS}" ]; then
  MULTIMACD_UDS=1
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
  UDS_DIR="/var/run/mmd"
  mkdir -p "${UDS_DIR}" /var/etc /var/status
  rm -f "${UDS_DIR}/mmd_bidcos.sock" "${UDS_DIR}/mmd_hmip.sock"

  COPRO_DEV="/dev/raw-uart"
  BMCOND_PID=""
  if [ -n "${BMCOND_ARGS}" ]; then
    COPRO_DEV="/tmp/bmcond-uart"
    rm -f "${COPRO_DEV}"
    export BMCOND_API_BIND="${BMCOND_API_BIND:-127.0.0.1}"
    # shellcheck disable=SC2086
    /usr/bin/busmatic-concentrator ${BMCOND_ARGS} --raw-uart="${COPRO_DEV}" &
    BMCOND_PID=$!
    # shellcheck disable=SC2329
    cleanup_bmcond() {
      kill "${BMCOND_PID}" 2>/dev/null || true
      wait "${BMCOND_PID}" 2>/dev/null || true
    }
    trap cleanup_bmcond EXIT TERM INT

    i=0
    while [ "$i" -lt 30 ]; do
      [ -c "${COPRO_DEV}" ] && break
      if ! kill -0 "${BMCOND_PID}" 2>/dev/null; then
        echo "ERROR: bmcond exited before creating ${COPRO_DEV}" >&2
        exit 1
      fi
      i=$((i + 1))
      sleep 1
    done
    if [ ! -c "${COPRO_DEV}" ]; then
      echo "ERROR: timed out waiting for ${COPRO_DEV}" >&2
      exit 1
    fi
  fi

  cat >/var/etc/multimacd.conf <<EOF
Coprocessor Device Path = ${COPRO_DEV}
Log Level = ${LOGLEVEL}
Log Identifier = multimac
Log Destination = Console
HmIP Cmdline Pattern = */crRFD*
Bidcos Cmdline Pattern = *rfd -c*
Transparent Cmdline Pattern = *update*
Bidcos Exe Pattern = */bin/rfd
Default Subsystem = HmIP
Loop Master Device = unix:${UDS_DIR}
Loop Slave Device Bidcos = mmd_bidcos
Loop Slave Device HmIP = mmd_hmip
EOF

  if [ -n "${BMCOND_PID}" ]; then
    /bin/multimacd -f /var/etc/multimacd.conf -l "${LOGLEVEL}" -c &
    MMD_PID=$!
    while kill -0 "${MMD_PID}" 2>/dev/null && kill -0 "${BMCOND_PID}" 2>/dev/null; do
      sleep 2 &
      wait $! || true
    done
    kill "${MMD_PID}" "${BMCOND_PID}" 2>/dev/null || true
    wait "${MMD_PID}" 2>/dev/null || true
    exit 1
  fi

  exec /bin/multimacd -f /var/etc/multimacd.conf -l "${LOGLEVEL}" -c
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
