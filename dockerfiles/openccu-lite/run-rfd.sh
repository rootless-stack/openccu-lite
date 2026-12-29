#!/bin/sh
# run-rfd.sh — BidCoS-RF interface daemon (local radio via /dev/mmd_bidcos,
# HM-CFG-USB-2 via libusb, BidCoS LAN gateways, or multimacd UDS bridge when
# MULTIMACD_UDS=1).
set -eu

MULTIMACD_UDS="${MULTIMACD_UDS:-}"

if [ -z "${MULTIMACD_UDS}" ] && [ ! -e /run/occulite/radio/rfd.enabled ]; then
  echo "openccu-rfd: disabled by radio plan"
  exit 0
fi

if [ -r /run/occulite/radio/rfd.env ]; then
  while IFS='=' read -r k v; do
    case "$k" in
      LOGLEVEL_RFD) LOGLEVEL_RFD="$v" ;;
    esac
  done </run/occulite/radio/rfd.env
fi

LOGLEVEL="${LOGLEVEL_RFD:-5}"

if [ -n "${MULTIMACD_UDS}" ]; then
  mkdir -p /var/etc /usr/local/etc/config/rfd
  PTY_PATH="/tmp/mmd_bidcos"
  rm -f "${PTY_PATH}"
  /usr/bin/uds-pty-bridge /var/run/mmd/mmd_bidcos.sock "${PTY_PATH}" &
  BRIDGE_PID=$!
  # shellcheck disable=SC2329
  cleanup_bridge() {
    kill "${BRIDGE_PID}" 2>/dev/null || true
    wait "${BRIDGE_PID}" 2>/dev/null || true
  }
  trap cleanup_bridge EXIT TERM INT

  i=0
  while [ "$i" -lt 30 ]; do
    [ -c "${PTY_PATH}" ] && break
    if ! kill -0 "${BRIDGE_PID}" 2>/dev/null; then
      echo "ERROR: uds-pty-bridge exited before creating ${PTY_PATH}" >&2
      exit 1
    fi
    i=$((i + 1))
    sleep 1
  done
  if [ ! -c "${PTY_PATH}" ]; then
    echo "ERROR: timed out waiting for ${PTY_PATH}" >&2
    exit 1
  fi

  sed "s|^ComPortFile = .*|ComPortFile = ${PTY_PATH}|" \
    /etc/config_templates/rfd.conf >/var/etc/rfd.conf

  IFACES="/usr/local/etc/config/InterfacesList.xml"
  if [ -f "${IFACES}" ] && ! grep -q '<name>BidCos-RF<' "${IFACES}"; then
    sed -i 's|</interfaces>|<ipc><name>BidCos-RF</name><url>xmlrpc_bin://127.0.0.1:32001</url><info>BidCos-RF</info></ipc>\n&|' "${IFACES}"
  fi

  /bin/rfd -f /var/etc/rfd.conf -l "${LOGLEVEL}" -c &
  RFD_PID=$!
  while kill -0 "${RFD_PID}" 2>/dev/null && kill -0 "${BRIDGE_PID}" 2>/dev/null; do
    sleep 2 &
    wait $! || true
  done
  kill "${RFD_PID}" "${BRIDGE_PID}" 2>/dev/null || true
  wait "${RFD_PID}" 2>/dev/null || true
  exit 1
fi

/usr/bin/occulited radio prep rfd

exec /bin/rfd -f /var/etc/rfd.conf -l "${LOGLEVEL}" -c
