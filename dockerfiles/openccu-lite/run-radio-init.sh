#!/bin/sh
# run-radio-init.sh — stack startup oneshot:
# 1. Applies staged .doFactoryReset or .doBackupRestore (rootless-safe)
# 2. Runs `occulited radio run` to detect all radio hardware (GPIO, USB,
#    HB-RF-USB/-2, HB-RF-ETH, HM-CFG-USB-2, LAN gateways), compute plan.json,
#    render /var/etc/*.conf + InterfacesList.xml, and write <daemon>.{env,enabled}.
set -eu

# shellcheck source=/dev/null
. /usr/libexec/openccu-lite/radio-helper.sh

rm -f /run/occulite/radio/bmcond.enabled
# BMCOND_DUAL coordinates the containers. Only the planner needs RADIO_BACKEND.
if [ -n "$BMCOND_DUAL" ]; then
  # This is private to the planner. Never reuse an earlier module's identity.
  export RADIO_BACKEND=external
  export RADIO_EXTERNAL_IDENTITY_FILE="$RADIO_RUN_DIR/identity.json"
  /usr/bin/bmcond-probe >"$RADIO_EXTERNAL_IDENTITY_FILE"
else
  export RADIO_BACKEND=auto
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

/usr/bin/occulited radio run
if [ -n "$BMCOND_DUAL" ]; then
  touch /run/occulite/radio/bmcond.enabled
fi
