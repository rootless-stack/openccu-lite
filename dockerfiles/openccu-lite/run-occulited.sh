#!/bin/sh
# run-occulited.sh — openccu-lite web UI, metadata store, lite-rpc, and system API.
set -eu

CONFIG_PATH="${OCCULITED_CONFIG:-/usr/local/etc/occulite/occulited.json}"
SESSION_DIR="${OCCULITED_SESSION_DIR:-/run/occulite/sessions}"
LISTEN_ADDR="${OCCULITED_LISTEN:-127.0.0.1:8183}"

mkdir -p \
  /usr/local/etc/config \
  /usr/local/etc/occulite \
  /run/occulite/sessions \
  /run/occulite/legacy-sessions \
  /run/occulite/gate-tokens \
  /run/occulite/public-views \
  /run/occulite/state

# Seed /etc/config/{timezone,TZ} from $TZ when missing so occulited reports the
# container's configured IANA timezone without overriding UI or backup settings.
if [ -n "${TZ:-}" ]; then
  tz="${TZ#:}"
  case "${tz}" in
    /*|*..*|"") ;;
    *)
      if [ -f "/usr/share/zoneinfo/${tz}" ]; then
        [ -f /usr/local/etc/config/timezone ] || printf '%s\n' "${tz}" >/usr/local/etc/config/timezone
        [ -f /usr/local/etc/config/TZ ] || printf '%s\n' "${tz}" >/usr/local/etc/config/TZ
      fi
      ;;
  esac
fi

if [ ! -f "${CONFIG_PATH}" ]; then
  printf '{}\n' >"${CONFIG_PATH}"
fi

# The host owns appliance management. Only private networking prevents LAN discovery.
disabled=network,firewall,remote-access,certificates,services,storage,hardware,power,system-update,radio-firmware,addon-management
if [ "${OPENCCU_PRIVATE_NETWORK:-0}" = 1 ]; then
  disabled="${disabled},lan-discovery"
fi

exec /usr/bin/occulited \
  --config "${CONFIG_PATH}" \
  --listen "${LISTEN_ADDR}" \
  --session-dir "${SESSION_DIR}" \
  --disable-features "${disabled}" \
  --log-directory /run/openccu-logs \
  --log text
