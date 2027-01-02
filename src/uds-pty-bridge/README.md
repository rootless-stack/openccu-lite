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
- The socket path must continue to name the same filesystem object. The
  bridge compares device and inode across connect, on socket traffic and
  about once a second while idle. An observed removal or replacement
  fails the session. A filesystem check cannot be atomic with a stream
  write, so this detects changes without promising delivery to a peer.
- While connected, `<pty-symlink-path>.connected` contains the bridge PID.
  The launcher cleans up both names before starting a new process.
- Each direction has one 4096-byte buffer. A blocked destination leaves the
  reverse path available. Each pending block has a two-second stall limit
  and a ten-second total write limit, including partial writes. Idle
  connections have no traffic deadline. A successful write can mean only
  that the kernel accepted the bytes.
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
The final image checks in `tests/validate.sh` also exercise the installed
binary and launch each proprietary client against a simulated backend.
