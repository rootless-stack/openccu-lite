# Architecture & Security Model

Instead of booting `/sbin/init` inside a single rootful `--privileged` container, `rootless-stack/openccu-lite` splits OpenCCU-Lite into single-process, unprivileged containers sharing one image (`ghcr.io/rootless-stack/openccu-lite:3`).

---

## Container Roles

| Container | Network | Memory Cap | Role |
| --- | --- | --- | --- |
| `openccu-radio-init` | `host` | `128M` | Applies staged `.sbk` restores/imports or factory resets, then runs `occulited radio run` to probe hardware and render daemon configs |
| `openccu-bmcond` *(optional)* | `host` | `128M` | Driverless dual-radio backend serving native Unix sockets to `rfd` and `hmipserver` via private PTY bridges |
| `openccu-multimacd` | `none` | `128M` | Kernel-driver UART multiplexer bridging `/dev/raw-uart*` via `/dev/eq3loop` into `/dev/mmd_hmip` and `/dev/mmd_bidcos` |
| `openccu-rfd` | `host` | `128M` | Classic Homematic (`BidCoS-RF`) daemon (`127.0.0.1:32001`) |
| `openccu-hmipserver` | `host` | `768M` | Java server running `HMIPServer.jar` (`HmIP-RF`, `HmIP-Wired`, `VirtualDevices` on `127.0.0.1:32010` & `39292`) or `HMServer.jar` (`VirtualDevices` only) |
| `openccu-hs485d` | `host` | `128M` | Classic Homematic Wired (`BidCoS-Wired`) daemon for `HMW-LGW` (`127.0.0.1:32000`) |
| `openccu-hmlangw` | `host` | `64M` | Optional BidCoS LAN-gateway responder (active only when `data/HMLGW` exists) |
| `openccu-occulited` | `host` | `256M` | Embedded Web UI, metadata store, backup/restore, system API, and `lite-rpc` (`127.0.0.1:8183`) |

### Optional Companion Units (`quadlet/optional/`)

See [docs/home-assistant.md](home-assistant.md):

| Container | Network | Memory Cap | Role |
| --- | --- | --- | --- |
| `openccu-caddy` | `host` | `128M` | Optional Caddy reverse proxy on `:80` (and optional self-signed `:443`) in front of `127.0.0.1:8183` |
| `openccu-loom` | `host` | `256M` | Optional [OpenCCU-Loom](https://github.com/SukramJ/openccu-loom) bridge (`:8119`) for Home Assistant (`homematicip_local` Loom backend / MQTT) |
| `openccu-logic` | `host` | `256M` | Optional [Logic](https://git.openccu-lite.de/openccu-lite/lite-addon-logic) engine (`127.0.0.1:8301` UI, `127.0.0.1:31310` RPC) for CCU programs & sysvars |

---

## Dynamic Startup & Hardware Planning

In dual mode, `openccu-bmcond` starts first and owns the radio for the lifetime of the stack. It has no dependency on the plan or the Compose readiness marker.

1. `openccu-radio-init` prepares the shared runtime directories. Compose keeps the planner alive to hold the shared tmpfs mounts. Quadlet uses a oneshot except in dual mode.
2. With `BMCOND_DUAL=1`, it probes both sockets and sets `RADIO_BACKEND=external`. An accepted module supplies `RADIO_EXTERNAL_IDENTITY_FILE`. Otherwise the planner publishes a [degraded plan](radio-modules.md#startup-without-a-radio) and keeps retrying. In all modes it then runs `occulited radio run`, writing `/run/occulite/radio/{plan.json,modules.json,<daemon>.env,<daemon>.enabled}`, `/var/etc/*.conf`, and `/usr/local/etc/config/InterfacesList.xml`.
3. Only planned radio daemons marked `.enabled` start:
   - **Quadlets:** `ConditionPathExists=%t/openccu-lite/run/radio/<daemon>.enabled` skips unused units cleanly.
   - **Compose:** `radio-init` writes `/run/occulite/compose-ready` once planning succeeds; consumers wait for it so unordered Docker restarts stay safe, and disabled services idle as healthy.

---

## Deployment Contract Tests

CI verifies Quadlet and Compose parity across default, HmIP-only `bmcond`, and dual `bmcond` setups (each with and without the private LAN pod). Run locally without hardware:

```sh
export PODMAN=$(awk '/^  PODMAN:/ {print $2}' .github/workflows/check.yml)
ENGINE=docker python3 tests/test_deployment.py   # or ENGINE=podman
```

---

## Security & Hardening Posture

- **Single unprivileged UID:** Every container runs as `openccu-svc` (`UserNS=keep-id:uid=1000,gid=1000` in Quadlets; `user: UID:GID` in Compose), so `occulited` needs no root privilege helper.
- **Zero capabilities & read-only root:** `DropCapability=ALL`, `NoNewPrivileges=true`, `ReadOnly=true`, and `noexec,nosuid,nodev` tmpfs mounts on every container. Real-time scheduling for `multimacd` uses PAM `RLIMIT_RTPRIO` (`90-openccu-svc.conf`) rather than `CAP_SYS_NICE`.
- **Scoped device access:** Host udev rules (`60-openccu-lite-radio.rules`) grant `0660` group access to radio devices — never `--privileged`.
- **Loopback-only RPC & `libbindlo.so`:** Core daemons bind exclusively to `127.0.0.1` while using `Network=host` so LAN gateways remain reachable. `openccu-hmipserver` preloads `libbindlo.so` to rewrite `HMIPServer`'s wildcard `:39292` bind to `127.0.0.1` and redirect `127.0.0.1:80` `/api/homematic.cgi` session checks to `127.0.0.1:8183`.

---

## Shared Volume Layout

| Quadlet Host Path | Compose Host Path | Container Mount | Backing | Contents |
| --- | --- | --- | --- | --- |
| `~/data` | `${OPENCCU_DATA_DIR:-./data}` | `/usr/local` | Disk | Pairings, keys, `occulited.json`, `meta.json`, `users.json`, `rfd.conf`, `crRFD/`, `groups.gson` |
| `%t/openccu-lite/run` | `openccu-run` | `/run/occulite` | `tmpfs` | Radio plan (`radio/`), session mirrors (`sessions/`), runtime state |
| `%t/openccu-lite/var` | `openccu-var` | `/var` | `tmpfs` | Rendered `/var/etc/*.conf`, `/var/hm_mode`, `/var/status/*`, `.handlers`, `/var/bmcond` |
