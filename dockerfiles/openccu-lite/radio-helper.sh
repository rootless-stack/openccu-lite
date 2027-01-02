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
  rm -f "$radio_pty" "$radio_pty.connected"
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

# Both clients stay idle while radio-init owns the ports. Read the final
# environment and run daemon prep only after the new plan is complete.
wait_for_radio() {
  [ -n "$BMCOND_DUAL" ] || return 0
  [ -e /run/occulite/radio/bmcond.pending ] || return 0
  trap 'exit 0' TERM INT
  touch "$RADIO_RUN_DIR/waiting"
  while [ -e /run/occulite/radio/bmcond.pending ]; do
    sleep 1 &
    wait "$!"
  done
  rm -f "$RADIO_RUN_DIR/waiting"
}

start_bridge() {
  test -e /run/occulite/radio/bmcond.enabled
  # Engine restores clients independently. Wait before Java opens its PTY
  # and starts its initial request timeout.
  trap 'exit 0' TERM INT
  socket="/var/bmcond/$1.sock"
  i=0
  until [ -S "$socket" ]; do
    if [ "$i" -ge 30 ]; then
      echo "Timed out waiting for $socket" >&2
      exit 1
    fi
    i=$((i + 1))
    sleep 1
  done
  start_radio_helper "$RADIO_RUN_DIR/$1" /usr/bin/uds-pty-bridge "$socket" "$RADIO_RUN_DIR/$1"
}

run_radio() {
  if [ -z "$HELPER_PID" ]; then
    exec "$@"
  fi
  "$@" &
  DAEMON_PID=$!
  echo "$DAEMON_PID" >"$RADIO_RUN_DIR/daemon.pid"
  disconnected=0
  while kill -0 "$DAEMON_PID" 2>/dev/null && kill -0 "$HELPER_PID" 2>/dev/null; do
    # Compose does not restart unhealthy containers. Bound the time a
    # running daemon can leave its PTY unopened, including after a close.
    if [ -n "$BMCOND_DUAL" ] && [ ! -f "$radio_pty.connected" ]; then
      disconnected=$((disconnected + 1))
      if [ "$disconnected" -gt 120 ]; then
        echo "No active bridge session for $radio_pty in 120 seconds" >&2
        exit 1
      fi
    else
      disconnected=0
    fi
    sleep 1 &
    wait $! || true
  done
  echo "Radio daemon or helper exited unexpectedly" >&2
  exit 1
}
