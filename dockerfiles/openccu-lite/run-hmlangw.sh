#!/bin/sh
# run-hmlangw.sh — optional BidCoS LAN-gateway mode (active only when
# /usr/local/HMLGW exists).
set -eu

if [ ! -e /run/occulite/radio/hmlangw.enabled ]; then
  echo "openccu-hmlangw: disabled by radio plan"
  exit 0
fi

/usr/bin/occulited radio prep hmlangw

HM_HMRF_SERIAL=""
if [ -r /var/hm_mode ]; then
  # shellcheck disable=SC1091
  . /var/hm_mode
fi

if [ -z "${HM_HMRF_SERIAL}" ]; then
  echo "ERROR: HM_HMRF_SERIAL missing in /var/hm_mode" >&2
  exit 1
fi
if [ ! -c /dev/mmd_bidcos ]; then
  echo "ERROR: /dev/mmd_bidcos missing (multimacd not up?)" >&2
  exit 1
fi

exec /bin/hmlangw -b -n "${HM_HMRF_SERIAL}" -s /dev/mmd_bidcos -r -1
