#!/bin/sh
# run-radio-init.sh — stack startup:
# 1. Applies staged .doFactoryReset or .doBackupRestore (rootless-safe)
# 2. Runs `occulited radio run` to detect all radio hardware (GPIO, USB,
#    HB-RF-USB/-2, HB-RF-ETH, HM-CFG-USB-2, LAN gateways), compute plan.json,
#    render /var/etc/*.conf + InterfacesList.xml, and write <daemon>.{env,enabled}.
set -eu

# shellcheck source=/dev/null
. /usr/libexec/openccu-lite/radio-helper.sh

radio=/run/occulite/radio
rm -f "$radio/bmcond.enabled" "$radio/bmcond.pending"
if [ -n "$BMCOND_DUAL" ]; then
  rm -f /run/occulite/compose-ready "$RADIO_RUN_DIR/ready"
  trap 'rm -f /run/occulite/compose-ready' EXIT
  trap 'exit 0' TERM INT
fi

mkdir -p \
  /usr/local/etc/config \
  /usr/local/etc/occulite \
  /usr/local/tmp \
  /var/etc \
  /var/status \
  /var/run \
  /run/occulite/radio \
  /run/occulite/sessions \
  /run/occulite/legacy-sessions \
  /run/occulite/gate-tokens \
  /run/occulite/public-views \
  /run/occulite/state

# Apply staged factory reset (mirrors occu-factory-reset.service without root)
if [ -e /usr/local/.doFactoryReset ]; then
  echo "openccu-radio-init: applying staged factory reset"
  find /usr/local -mindepth 1 -maxdepth 1 ! -name tmp -exec rm -rf -- {} +
  rm -f /usr/local/.doFactoryReset
  mkdir -p /usr/local/etc/config /usr/local/etc/occulite
fi

# Apply staged backup restore or OpenCCU import (mirrors occu-backup-restore.service)
if [ -r /usr/local/.doBackupRestore ] && [ -f /usr/local/tmp/usr_local.tar.gz ]; then
  echo "openccu-radio-init: applying staged backup restore"
  rm -rf /usr/local/etc/occulite/sessions
  # Clear /usr/local except tmp (which holds .occulite-box-identity, .occulite-hmsl,
  # and usr_local.tar.gz) and directories marked .nobackup
  find /usr/local -mindepth 1 -maxdepth 1 ! -name tmp -exec rm -rf -- {} +
  tar --no-same-owner --warning=no-timestamp -C / -xzf /usr/local/tmp/usr_local.tar.gz
  rm -f /usr/local/.doBackupRestore /usr/local/tmp/usr_local.tar.gz
  mkdir -p /usr/local/etc/config /usr/local/etc/occulite
fi

# Seed /var/hm_mode if missing so occulited radio run sees OCI host metadata
if [ ! -f /var/hm_mode ]; then
  printf "HM_HOST='oci'\nHM_MODE='NORMAL'\n" >/var/hm_mode
fi

if [ -z "$BMCOND_DUAL" ]; then
  export RADIO_BACKEND=auto
  exec /usr/bin/occulited radio run
fi

# Dual mode keeps one planner alive. A failed probe must not block the UI,
# overwrite the saved module pin, or let a client claim the probe sockets.
export RADIO_BACKEND=external
identity=$RADIO_RUN_DIR/identity.json
identity_tmp=$RADIO_RUN_DIR/identity.json.tmp
rm -f "$identity" "$identity_tmp"
unset RADIO_EXTERNAL_PROBE_PATH RADIO_EXTERNAL_IDENTITY_FILE
last=""
while :; do
  if /usr/bin/bmcond-probe >"$identity_tmp" && mv -f "$identity_tmp" "$identity"; then
    RADIO_EXTERNAL_LABEL="${RADIO_EXTERNAL_LABEL:-bmcond}" \
      RADIO_EXTERNAL_IDENTITY_FILE="$identity" /usr/bin/occulited radio run
    touch "$radio/bmcond.enabled"
    rm -f "$radio/bmcond.pending"
    break
  else
    status=$?
    rm -f "$identity_tmp"
  fi
  case "$status" in
    2) reason="Radio replacement awaiting confirmation" ;;
    *) reason="Radio unavailable - retrying" ;;
  esac
  if [ "$last" != "$reason" ]; then
    echo "$reason" >&2
    printf '%s\n' "$reason" >"$radio/bmcond.pending"
    RADIO_EXTERNAL_LABEL="$reason" /usr/bin/occulited radio run
    touch "$RADIO_RUN_DIR/ready" /run/occulite/compose-ready
    last=$reason
  fi
  sleep 10 &
  wait "$!"
done

# Leave both ports exclusively to the clients once planning succeeds.
touch "$RADIO_RUN_DIR/ready" /run/occulite/compose-ready
sleep infinity &
wait "$!"
