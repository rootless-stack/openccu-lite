#!/bin/sh
# One owner of the module and both direct ports. No HTTP control API.
set -eu
: "${BMCOND_ARGS:?Set the radio transport on the bmcond service}"
test -e /run/occulite/radio/bmcond.enabled
umask 077
dir=/var/bmcond
install -d -m 0700 "$dir"
# Lock the module before startup. bmcond handles stale socket paths.
exec 9>"$dir/owner.lock"
flock -n 9
export BMCOND_API_PORT=0
set -f
# shellcheck disable=SC2086
exec /usr/bin/busmatic-concentrator ${BMCOND_ARGS} \
  --bidcos="unix:$dir/mmd_bidcos.sock" --hmip="unix:$dir/mmd_hmip.sock"
