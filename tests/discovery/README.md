# Disposable LAN Discovery Responder (`tests/discovery`)

Test-only Go responder and client probe for validating OpenCCU LAN discovery
from `occulited`'s real `internal/hbrfeth` and `internal/eq3disc` clients,
especially when comparing host networking against a private `pasta` pod.

- Not built into any production container image.
- Does not modify `vendor/occulited/` in place; `run.sh` overlays the `.go`
  files into a temporary copy of `vendor/occulited`.
- Uses synthetic test identities only, never emits unsolicited announcements,
  enforces `--allow-client`, rejects eQ-3 writes (`OpWrite`), and stops
  automatically after `--duration`.

## Local Tests

```sh
./tests/discovery/run.sh test
```

## Cross-Compile for Raspberry Pi

```sh
./tests/discovery/run.sh build linux/arm/v7 /tmp/discovery-sim-armv7
./tests/discovery/run.sh build linux/arm64 /tmp/discovery-sim-arm64
```

## Bounded LAN Run (Example: Pi 3 responder, Pi 5 client)

```sh
# On the responder host (e.g. 192.168.70.3, eth0):
/tmp/discovery-sim-armv7 serve \
  --mode=both \
  --fixture=both \
  --iface=eth0 \
  --ip=192.168.70.3 \
  --allow-client=192.168.70.2 \
  --http-addr=192.168.70.3:18080 \
  --duration=120s

# On the client host (host network control):
/tmp/discovery-sim-arm64 probe --mode=both --http-port=18080

# Inside a private pasta pod on the client host:
podman run --rm --network=pasta -v /tmp/discovery-sim-arm64:/probe:ro,Z \
  alpine /probe probe --mode=both --http-port=18080
```

> Note: If TCP port 80 is already occupied on the responder host (e.g. by
> Caddy), use a high port (`--http-addr=<ip>:18080`) with `probe --http-port=18080`
> so production services stay untouched. Full UI `/sysinfo.json` metadata
> testing requires a responder with free port 80.
