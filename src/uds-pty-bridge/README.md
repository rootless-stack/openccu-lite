# uds-pty-bridge

Each radio client runs one Linux bridge. It publishes a symlink to a private
raw PTY and relays bytes between the PTY and a Unix stream socket. The
launcher owns the parent directory and supervises the client and bridge
together. Only bmcond needs access to the physical radio.

```sh
uds-pty-bridge /var/bmcond/mmd_hmip.sock /tmp/radio/mmd_hmip
```

## Session contract

- The symlink must be absent at startup. The launcher creates the private
  directory and removes stale links. The bridge removes its link on exit.
- Opening the slave starts a backend connection. A missing or busy listener
  gets up to 30 seconds to become available. An observed close during this
  wait discards queued commands from that client.
- Each direction has one 4096-byte buffer. A blocked destination leaves the
  reverse path available. Two seconds without write progress fails the session.
- A PTY hangup closes the socket and resets the terminal for the next open.
  Clients must allow the hangup to be observed between sessions.
- Backend EOF gives the client up to two seconds to read the final buffered
  input. The bridge exits with status 1 so the supervisor restarts the
  client with fresh protocol state. No commands are replayed.
- SIGINT and SIGTERM exit with status 0. Invalid usage exits with status 2.

## Development

Run from this directory on Linux with a mounted devpts filesystem.
Tests use real terminals and Unix sockets and require no radio hardware.

CI requires clean formatting and passing vet and test runs.

```sh
gofmt -l .  # prints nothing
go vet ./... && go test ./...
```

For race detection and a separate production build, run

```sh
go test -race ./...
CGO_ENABLED=0 go build -trimpath -o /tmp/uds-pty-bridge .
BRIDGE_BIN=/tmp/uds-pty-bridge go test -count=1 ./...
```

The image build runs the process tests against the compiled Go executable.
The same tests can exercise the retained C reference. The white-box tests
in `pty_linux_test.go` always exercise Go internals.

```sh
cc -O2 -Wall -Wextra -Werror ../../dockerfiles/openccu-lite/uds-pty-bridge.c \
  -o /tmp/uds-pty-bridge-c -lutil
BRIDGE_BIN=/tmp/uds-pty-bridge-c go test -count=1 ./...
```

The final image checks in `tests/validate.sh` also exercise the installed
binary and launch each proprietary client against a simulated backend.
