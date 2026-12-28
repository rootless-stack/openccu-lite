#!/bin/sh
# run-occulited.sh — openccu-lite web UI, metadata store, lite-rpc, and system API.
set -eu

CONFIG_PATH="${OCCULITED_CONFIG:-/usr/local/etc/occulite/occulited.json}"
SESSION_DIR="${OCCULITED_SESSION_DIR:-/run/occulite/sessions}"
LISTEN_ADDR="${OCCULITED_LISTEN:-127.0.0.1:8183}"

mkdir -p \
  /usr/local/etc/occulite \
  /run/occulite/sessions \
  /run/occulite/legacy-sessions \
  /run/occulite/gate-tokens \
  /run/occulite/public-views \
  /run/occulite/state

if [ ! -f "${CONFIG_PATH}" ]; then
  printf '{}\n' >"${CONFIG_PATH}"
fi

exec /usr/bin/occulited \
  --config "${CONFIG_PATH}" \
  --listen "${LISTEN_ADDR}" \
  --session-dir "${SESSION_DIR}" \
  --log text
