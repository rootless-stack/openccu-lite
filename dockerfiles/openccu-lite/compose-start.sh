#!/bin/sh
# Docker Engine restores containers independently of Compose depends_on.
set -eu
ready=/run/occulite/compose-ready

idle() {
  sleep infinity &
  wait "$!"
}

# Leave explicit "docker compose run SERVICE COMMAND" invocations alone.
case "$1" in
  # The planner needs both bmcond ports before it can publish compose-ready.
  /usr/libexec/openccu-lite/run-bmcond.sh) exec "$@" ;;
  /usr/libexec/openccu-lite/run-*.sh) ;;
  *) exec "$@" ;;
esac

trap 'exit 0' TERM INT
service=${1##*/run-}
service=${service%.sh}
if [ "$service" = radio-init ]; then
    # The dual planner publishes readiness itself and retries in place.
    if [ "${BMCOND_DUAL:-}" = 1 ]; then exec "$@"; fi
    # Keep both tmpfs volumes mounted after the one-shot planner exits.
    trap 'rm -f "$ready"' EXIT
    rm -f "$ready"
    "$@"
    test -s /run/occulite/radio/plan.json
    touch "$ready"
    idle
    exit 0
fi

until [ -e "$ready" ]; do sleep 1; done
case "$service" in
  occulited) exec "$@" ;;
  hmipserver)
    if [ -n "${BMCOND_ARGS:-}" ]; then
      exec "$@"
    fi
    if [ -e /run/occulite/radio/hmipserver.fatal ]; then
      touch /tmp/hmipserver-fatal
      cat /run/occulite/radio/hmipserver.fatal >&2
      idle
      exit 0
    fi ;;
esac
if [ ! -e "/run/occulite/radio/$service.enabled" ]; then
  echo "openccu-$service: disabled by radio plan"
  touch /tmp/disabled
  idle
  exit 0
fi
exec "$@"
