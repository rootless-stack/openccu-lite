# Architecture & Security Model

Unlike traditional CCU containers that boot a full OS init (`/sbin/init`) inside a single rootful `--privileged` container, `rootless-stack/openccu-lite` splits OpenCCU-Lite into small, single-process, unprivileged containers sharing one image (`ghcr.io/rootless-stack/openccu-lite:3`).

---

## Container Roles

| Container | Network | Memory Cap | Role |
| --- | --- | --- | --- |
| `openccu-radio-init` | `host` | `128M` | Applies staged `.sbk` restores/imports or factory resets, then runs `occulited radio run` to probe hardware and render daemon configs |
| `openccu-multimacd` | `none` | `128M` | UART multiplexer bridging one physical `/dev/raw-uart*` via `/dev/eq3loop` into `/dev/mmd_hmip` and `/dev/mmd_bidcos` |
| `openccu-rfd` | `host` | `128M` | Classic Homematic (`BidCoS-RF`) interface daemon (`127.0.0.1:32001`) |
| `openccu-hmipserver` | `host` | `768M` | Java server running `HMIPServer.jar` (`HmIP-RF`, `HmIP-Wired`, `VirtualDevices` on `127.0.0.1:32010` & `39292`) or `HMServer.jar` (`VirtualDevices` only when `HmIP=none`) |
| `openccu-hs485d` | `host` | `128M` | Classic Homematic Wired (`BidCoS-Wired` RS485) daemon for `HMW-LGW-O-DR-GS-EU` (`127.0.0.1:32000`) |
| `openccu-hmlangw` | `host` | `64M` | Optional BidCoS LAN-gateway responder (active only when `data/HMLGW` exists) |
| `openccu-occulited` | `host` | `256M` | Embedded Svelte 5 Web UI, metadata store, backup/restore, system API, and `lite-rpc` (`127.0.0.1:8183`) |

### Optional Companion Units (`quadlet/optional/`)

These units are opt-in and not copied by default — see [docs/home-assistant.md](home-assistant.md):

| Container | Network | Memory Cap | Role |
| --- | --- | --- | --- |
| `openccu-caddy` | `host` | `128M` | Optional Caddy reverse proxy on `:80` (and optionally self-signed `:443`) in front of `127.0.0.1:8183` |
| `openccu-loom` | `host` | `256M` | Optional [OpenCCU-Loom](https://github.com/SukramJ/openccu-loom) bridge (`:8119`, `amd64`/`arm64`/`arm/v7`) for Home Assistant (`homematicip_local` Loom backend or MQTT Discovery) |
| `openccu-logic` | `host` | `256M` | Optional [Logic](https://git.openccu-lite.de/openccu-lite/lite-addon-logic) engine (`127.0.0.1:8301` UI, `127.0.0.1:31310` RPC, `amd64`/`arm64`/`arm/v7`) for CCU programs & system variables |

---

## Dynamic Startup & Hardware Planning

1. On stack start, `openccu-radio-init` prepares the shared runtime directories. Quadlet runs it as a one-shot service. Compose keeps it running to hold both tmpfs mounts open.
2. It executes `occulited radio run`, which probes connected `/dev/raw-uart*` nodes and USB adapters (`1b1f:c00f`), reads user selections from `hmip_user.conf`, `rfd.conf`, `hs485d.conf`, and `/usr/local/HMLGW`, and writes:
   - `/run/occulite/radio/plan.json` and `modules.json`
   - `/run/occulite/radio/<daemon>.env` and `<daemon>.enabled` activation markers
   - `/var/hm_mode`, `/var/etc/{multimacd,rfd,crRFD,HMServer,hs485d}.conf`, `/var/etc/log4j2.xml`, and `/usr/local/etc/config/InterfacesList.xml`
3. Only the daemons marked `.enabled` actually run:
   - **Podman Quadlets:** `ConditionPathExists=%t/openccu-lite/run/radio/<daemon>.enabled` skips unused units cleanly (`inactive (dead)`).
   - **Docker Compose:** `radio-init` publishes `/run/occulite/compose-ready` after the planner succeeds. Compose waits for its health check. Every consumer also waits for this marker because Docker can restore containers in any order under `restart: unless-stopped`. Disabled services idle with a healthy status. A fatal HmIP marker blocks startup without a restart loop. Direct bmcond mode starts HMIPServer independently of kernel device detection.

---

## Security & Hardening Posture

- **Unprivileged user isolation:** Every container runs as `openccu-svc` (`UserNS=keep-id:uid=1000,gid=1000` in Quadlets; `user: UID:GID` in Compose). Because all containers in the stack share that single unprivileged UID, `occulited`'s internal file/backup/radio operations succeed in-process without a root privilege helper daemon.
- **Zero Linux capabilities:** `DropCapability=ALL` and `NoNewPrivileges=true` on every container. Real-time scheduling (`SCHED_RR`) for `multimacd` is granted via PAM `RLIMIT_RTPRIO` (`90-openccu-svc.conf`) rather than `CAP_SYS_NICE`.
- **Read-only root filesystems:** Every container runs with `ReadOnly=true` and `noexec,nosuid,nodev` tmpfs mounts.
- **Device access via udev groups:** Radio character devices (`/dev/raw-uart*`, `/dev/eq3loop`, `/dev/mmd_*`, `1b1f:c00f`) are granted `0660` group permissions to `openccu-svc` on the host — never `--privileged`.
- **Loopback-only RPC & `libbindlo.so` shim:**
  - `occulited` (`8183`, callbacks `8184`), `rfd` (`32001`), `hmipserver` (`32010`), and `hs485d` (`32000`) bind exclusively to `127.0.0.1` while using `Network=host` so `HmIP-HAP`, `HmIPW-DRAP`, `HM-LGW`, and `HMW-LGW` remain reachable on the LAN without NAT breakage.
  - `openccu-hmipserver` preloads `/usr/lib/openccu-lite/libbindlo.so`, which (1) rewrites `HMIPServer`'s wildcard `0.0.0.0`/`::` bind on port `39292` (`VirtualDevices`) to `127.0.0.1`, and (2) redirects `HMIPServer`'s loopback `127.0.0.1:80` `/api/homematic.cgi` heating-group session verification directly to `127.0.0.1:8183` (`occulited`), removing any need for a port-80 proxy rule on the host.

---

## Shared Volume Layout

| Host Path (Quadlet) | Host Path (Compose) | Container Mount | Backing | Contents |
| --- | --- | --- | --- | --- |
| `~/data` | `${OPENCCU_DATA_DIR:-./data}` | `/usr/local` | Persistent disk | Pairings, keys, `occulited.json`, `meta.json`, `users.json`, `rfd.conf`, `crRFD/`, `groups.gson` |
| `%t/openccu-lite/run` | `openccu-run` volume | `/run/occulite` | RAM (`tmpfs`) | Radio plan (`radio/`), login session mirrors (`sessions/`), runtime state |
| `%t/openccu-lite/var` | `openccu-var` volume | `/var` | RAM (`tmpfs`) | Rendered `/var/etc/*.conf`, `/var/hm_mode`, `/var/status/*`, XML-RPC `.handlers` |
