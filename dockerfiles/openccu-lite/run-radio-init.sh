#!/bin/sh
# run-radio-init.sh — stack startup oneshot:
# 1. Applies staged .doFactoryReset or .doBackupRestore (rootless-safe)
# 2. Runs `occulited radio run` to detect all radio hardware (GPIO, USB,
#    HB-RF-USB/-2, HB-RF-ETH, HM-CFG-USB-2, LAN gateways), compute plan.json,
#    render /var/etc/*.conf + InterfacesList.xml, and write <daemon>.{env,enabled}.
set -eu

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

# Seed /var/hm_mode if missing so occulited radio run sees OCI host metadata
if [ ! -f /var/hm_mode ]; then
  printf "HM_HOST='oci'\nHM_MODE='NORMAL'\n" >/var/hm_mode
fi

exec /usr/bin/occulited radio run
