#!/bin/sh
# Sourced by the radio launchers. Each container owns at most one helper.
case "${BMCOND_DUAL:-}" in
  1|yes|true) BMCOND_DUAL=1 ;;
  ''|0|no|false) BMCOND_DUAL="" ;;
  *) echo "Invalid BMCOND_DUAL (expected 1 or 0)" >&2; exit 2 ;;
esac
export BMCOND_DUAL
RADIO_RUN_DIR=/tmp/radio
install -d -m 0700 "$RADIO_RUN_DIR"
HELPER_PID=""
DAEMON_PID=""

# shellcheck disable=SC2329
stop_radio() {
  trap '' TERM INT
  for child in "$DAEMON_PID" "$HELPER_PID"; do
    [ -z "$child" ] || kill "$child" 2>/dev/null || true
  done
  # A blocked serial client must not keep the supervisor alive after EOF.
  for _ in 1 2 3 4 5; do
    if ! kill -0 "$DAEMON_PID" 2>/dev/null && ! kill -0 "$HELPER_PID" 2>/dev/null; then break; fi
    sleep 1
  done
  for child in "$DAEMON_PID" "$HELPER_PID"; do
    [ -z "$child" ] || kill -KILL "$child" 2>/dev/null || true
    [ -z "$child" ] || wait "$child" 2>/dev/null || true
  done
}

start_radio_helper() {
  radio_pty=$1
  shift
  rm -f "$radio_pty"
  "$@" &
  HELPER_PID=$!
  trap stop_radio EXIT
  trap 'exit 0' TERM INT
  echo "$HELPER_PID" >"$RADIO_RUN_DIR/helper.pid"
  i=0
  while [ "$i" -lt 30 ]; do
    if ! kill -0 "$HELPER_PID" 2>/dev/null; then
      echo "Radio helper exited before creating $radio_pty" >&2
      exit 1
    fi
    [ ! -c "$radio_pty" ] || return 0
    i=$((i + 1))
    sleep 1
  done
  echo "Timed out waiting for $radio_pty" >&2
  exit 1
}

start_bmcond() {
  export BMCOND_API_BIND="${BMCOND_API_BIND:-127.0.0.1}"
  # BMCOND_ARGS is a whitespace-separated list of options.
  set -f
  # shellcheck disable=SC2086
  start_radio_helper "$RADIO_RUN_DIR/bmcond-uart" /usr/bin/busmatic-concentrator ${BMCOND_ARGS} --raw-uart="$RADIO_RUN_DIR/bmcond-uart"
  set +f
}

start_bridge() {
  test -e /run/occulite/radio/bmcond.enabled
  # Engine restores clients independently. Wait before Java opens its PTY
  # and starts its initial request timeout.
  trap 'exit 0' TERM INT
  until [ -S /var/bmcond/mmd_bidcos.sock ] && [ -S /var/bmcond/mmd_hmip.sock ]; do sleep 1; done
  start_radio_helper "$RADIO_RUN_DIR/$1" /usr/bin/uds-pty-bridge "/var/bmcond/$1.sock" "$RADIO_RUN_DIR/$1"
}

run_radio() {
  if [ -z "$HELPER_PID" ]; then
    exec "$@"
  fi
  "$@" &
  DAEMON_PID=$!
  echo "$DAEMON_PID" >"$RADIO_RUN_DIR/daemon.pid"
  while kill -0 "$DAEMON_PID" 2>/dev/null && kill -0 "$HELPER_PID" 2>/dev/null; do
    sleep 1 &
    wait $! || true
  done
  echo "Radio daemon or helper exited unexpectedly" >&2
  exit 1
}
