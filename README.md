# rootless-stack / openccu-lite

[![images](https://github.com/rootless-stack/openccu-lite/actions/workflows/images.yml/badge.svg)](https://github.com/rootless-stack/openccu-lite/actions/workflows/images.yml)
[![check](https://github.com/rootless-stack/openccu-lite/actions/workflows/check.yml/badge.svg)](https://github.com/rootless-stack/openccu-lite/actions/workflows/check.yml)
[![upstream-submodules](https://github.com/rootless-stack/openccu-lite/actions/workflows/upstream-submodules.yml/badge.svg)](https://github.com/rootless-stack/openccu-lite/actions/workflows/upstream-submodules.yml)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

Rootless, multi-arch (`amd64`, `arm64`, `arm/v7`) container stack for [openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite) — Homematic & Homematic IP without ReGaHSS, running unprivileged with read-only root filesystems, zero Linux capabilities, and no `--privileged`.

- **Protocols:** `HmIP-RF`, `HmIP-Wired` (`HmIPW-DRAP`), `BidCoS-RF`, `BidCoS-Wired` (`HMW-LGW`), and heating groups (`VirtualDevices`).
- **Driverless mode (experimental):** Bundles [tostmann/bmcond](https://github.com/tostmann/bmcond) and a [Go PTY bridge](src/uds-pty-bridge/) so **dual-radio (`BidCoS-RF` + `HmIP-RF`)** and **HmIP-only** setups run **without host DKMS kernel modules** (`HB-RF-ETH`, `HB-RF-USB(-2)`, `HmIP-RFUSB`, or local UART like `/dev/ttyAMA0`).
- **Deployments:** [Docker Compose](docker-compose.yml) *(standard)* · [Podman Quadlets](quadlet/) *(advanced, [optional units](quadlet/optional/))* · [private LAN pod](docs/lan-pod.md).

## Images

All images are built from source for `amd64`, `arm64`, and `arm/v7` and signed with Sigstore + Rekor:

| Image | Tags | Role |
| --- | --- | --- |
| [`ghcr.io/rootless-stack/openccu-lite`](https://github.com/rootless-stack/openccu-lite/pkgs/container/openccu-lite) | `:3`, `:3.0`, `:3.0.3` | Core stack (`radio-init`, `bmcond`, `multimacd`, `rfd`, `hmipserver`, `hs485d`, `hmlangw`, `occulited`) |
| [`ghcr.io/rootless-stack/openccu-loom`](https://github.com/rootless-stack/openccu-lite/pkgs/container/openccu-loom) | `:0`, `:0.131`, `:0.131.0` | Optional [OpenCCU-Loom](https://github.com/SukramJ/openccu-loom) bridge for Home Assistant, MQTT, REST/WS, MCP, Matter |
| [`ghcr.io/rootless-stack/openccu-hmm`](https://github.com/rootless-stack/openccu-lite/pkgs/container/openccu-hmm) | `:4.0.1` | Optional [Homematic Manager](docs/home-assistant.md#homematic-manager) for device setup and direct links |
| [`ghcr.io/rootless-stack/openccu-logic`](https://github.com/rootless-stack/openccu-lite/pkgs/container/openccu-logic) | `:1`, `:1.0.0-rc.0` | Optional [Logic](https://git.openccu-lite.de/openccu-lite/lite-addon-logic) engine for CCU programs & system variables |

---

## Quick Start

### 1. Choose a Radio Mode & Prepare the Host

| Mode | Host DKMS? | Best for |
| --- | --- | --- |
| **Driverless (`bmcond`)** *(experimental\*)* | **None** | Stock kernels, Raspberry Pi 5, NAS/Docker hosts, immutable Linux. Supports **dual-radio (`BidCoS-RF` + `HmIP-RF`)** on `DualCoPro_App` modules and **HmIP-only**. |
| **Kernel drivers (`piVCCU`)** | `pivccu-modules-dkms` | Mature kernel-driver path; required for `hmlangw` LAN-gateway responder mode or modules without `DualCoPro_App`. |
| **LAN gateways / `HM-CFG-USB-2` only** | **None** | `HM-LGW`, `HMW-LGW`, `HM-CFG-USB-2`, or radioless `VirtualDevices` — see [docs/radio-modules.md](docs/radio-modules.md). |

*\*Hardware-tested so far in dual-radio mode with `HM-MOD-RPI-PCB` on Raspberry Pi GPIO (`/dev/ttyAMA0`) and `HB-RF-USB`. Reports on `HB-RF-USB-2`, `HB-RF-ETH`, `HmIP-RFUSB`, and `RPI-RF-MOD` are welcome.*

#### 1a. Clone the repo, create the service user, and install udev rules (all modes)

Run as `root`:

```sh
git clone https://github.com/rootless-stack/openccu-lite /opt/rootless-stack/openccu-lite
R=/opt/rootless-stack/openccu-lite

useradd --create-home --home-dir /srv/openccu-svc --shell /usr/sbin/nologin openccu-svc
install -m 0644 "$R/host/udev/60-openccu-lite-radio.rules" /etc/udev/rules.d/
udevadm control --reload-rules
udevadm trigger --subsystem-match=raw-uart --subsystem-match=eq3loop --subsystem-match=usb --subsystem-match=tty
```

*(Skip the udev rules if you only use `HB-RF-ETH` or LAN gateways.)*

#### 1b. Optional: Install `piVCCU` kernel drivers (Kernel-driver mode only)

Skip this step if using **Driverless (`bmcond`)** or **LAN gateways only**. On Debian / Ubuntu / Raspberry Pi OS, run as `root`:

```sh
# Add piVCCU APT repo (expected key fingerprint: 2EE7 5239 FB96 1829 848D 0AA0 5412 30BA 05C3 8BC4)
install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://apt.pivccu.de/piVCCU/public.key -o /etc/apt/keyrings/pivccu.asc
gpg --show-keys --with-fingerprint /etc/apt/keyrings/pivccu.asc

echo 'deb [signed-by=/etc/apt/keyrings/pivccu.asc] https://apt.pivccu.de/piVCCU stable main' \
  >/etc/apt/sources.list.d/pivccu.list
apt-get update
apt-get install -y dkms "linux-headers-$(uname -r)" pivccu-modules-dkms

install -m 0644 /opt/rootless-stack/openccu-lite/host/modules-load.d/openccu-lite.conf /etc/modules-load.d/
modprobe eq3_char_loop
install -m 0644 /opt/rootless-stack/openccu-lite/host/limits.d/90-openccu-svc.conf /etc/security/limits.d/
systemctl restart "user@$(id -u openccu-svc).service" || true
```

*(Raspberry Pi GPIO headers, UEFI Secure Boot, or non-APT distros: see [docs/host-setup.md](docs/host-setup.md).)*

---

### 2. Deploy the Stack

Only the daemons required by your radio configuration start; unused ones stay stopped.

#### Option A: Docker Compose (Standard)

```sh
cd /opt/rootless-stack/openccu-lite
cp config/env.example .env
# Set OPENCCU_UID, OPENCCU_GID, OPENCCU_RADIO_GID to `id openccu-svc`
# and OPENCCU_DATA_DIR=/srv/openccu-svc/data

mkdir -p /srv/openccu-svc/data && chown openccu-svc:openccu-svc /srv/openccu-svc/data
```

Compose uses a private bridge by default. For LAN auto-discovery or host RPC, append `-f compose.host.yml` last, before `up` (see [networking](docs/lan-pod.md)). Choose the file for your radio mode.

```sh
# Driverless dual-radio (BidCoS-RF + HmIP-RF, experimental):
BMCOND_ARGS="-E 192.0.2.50" \
  docker compose -f docker-compose.yml -f compose.bmcond-dual.example.yml up -d

# Driverless HmIP-only (experimental):
BMCOND_ARGS="-E 192.0.2.50 --start-app" \
  docker compose -f docker-compose.yml -f compose.bmcond.example.yml up -d

# Kernel drivers (piVCCU):
docker compose up -d
```

> **Note:** In Compose, `radio-init` stays running to keep the shared tmpfs volumes alive, and disabled daemons idle with a healthy status. After changing radio settings, run `docker compose down && docker compose up -d`.

#### Option B: Rootless Podman Quadlets (Advanced)

For systemd-managed user services, per-unit memory caps, and automatic Sigstore-verified updates:

1. Enable lingering and install the shared seccomp profile once as `root`:

   ```sh
   grep openccu-svc /etc/subuid /etc/subgid   # verify subordinate UID/GID ranges exist
   loginctl enable-linger openccu-svc
   install -d -m 0755 /etc/containers/seccomp
   curl -fsSL https://raw.githubusercontent.com/rootless-stack/base/main/seccomp/rootless-stack.json \
     -o /etc/containers/seccomp/rootless-stack.json
   ```

2. Install the base units as `openccu-svc`:

   ```sh
   sudo -u openccu-svc -H -s
   export XDG_RUNTIME_DIR="/run/user/$(id -u)"
   cd ~ && umask 077
   R=/opt/rootless-stack/openccu-lite

   mkdir -p config data .config/containers/systemd .config/systemd/user
   cp "$R/config/env.example" config/env   # edit TZ if needed
   cp "$R/quadlet/"*.container .config/containers/systemd/
   cp "$R/systemd/"* .config/systemd/user/

   # Private networking (Podman 5.4+ with pasta). Omit for host networking.
   units="$HOME/.config/containers/systemd"
   install -Dm644 "$R/quadlet/lan/caddy/Caddyfile" config/lan-caddy/Caddyfile
   for unit in openccu-lan.pod openccu-relay.container; do
       install -m644 "$R/quadlet/lan/$unit.example" "$units/$unit"
   done
   for member in occulited hmipserver rfd hs485d; do
       install -Dm644 "$R/quadlet/lan/member.conf" "$units/openccu-$member.container.d/lan.conf"
   done
   ```

3. **If using Driverless (`bmcond`):** install the backend unit and drop-ins before starting (set `BMCOND_ARGS` for your adapter, e.g. `-E 192.0.2.50`, `-U 10c4:8c07`, `-U 1b1f:c020`, or `-t /dev/ttyAMA0` — full details in [docs/radio-modules.md](docs/radio-modules.md#driverless-mode-via-bmcond-no-host-dkms--experimental)):

   - **Dual-radio (`BidCoS-RF` + `HmIP-RF`):** copy `quadlet/optional/openccu-bmcond.container` and the three `*-dual.conf.example` drop-ins into `openccu-{radio-init,rfd,hmipserver}.container.d/dual.conf`.
   - **HmIP-only:** copy `openccu-radio-init-radioless.conf.example` into `openccu-{radio-init,rfd}.container.d/radioless.conf` and `openccu-hmipserver-bmcond.conf.example` into `openccu-hmipserver.container.d/bmcond.conf`.

4. Enable and start:

   ```sh
   systemctl --user daemon-reload
   systemctl --user enable --now openccu.service
   systemctl --user status 'openccu*'
   ```

---

### 3. Reverse Proxy & Initial Login

Compose publishes Caddy on `127.0.0.1:8080`. Set `OPENCCU_HTTP_BIND=<trusted-LAN-IP>:8080` for direct HTTP or use a TLS reverse proxy. With Compose, change the upstream below to `127.0.0.1:8080`. Host mode and Quadlets use `127.0.0.1:8183`.

For Quadlets, either deploy the bundled optional Caddy unit ([docs/home-assistant.md](docs/home-assistant.md#part-1--optional-caddy-reverse-proxy-openccu-caddy)) or point your existing reverse proxy at it without response buffering:

```caddyfile
ccu.home.example {
    reverse_proxy 127.0.0.1:8183 {
        flush_interval -1
    }
}
```

Open the UI in your browser to create the admin account and accept the HMSL 2.0 license. *(Tip: add your proxy IP to `auth.trusted_proxies` in `data/etc/occulite/occulited.json` so login rate-limiting sees real client IPs.)*

For **Home Assistant** (`openccu-loom`) or **CCU programs** (`openccu-logic`), see [docs/home-assistant.md](docs/home-assistant.md).

---

## Stack logs

**System → Log** shows the stack's recent stdout and stderr. Select a unit
to filter by service, enable auto refresh to poll every five seconds, or
download the matching entries. The directory is temporary and each file
is cleared when the next record would exceed 256 KiB.

- **Docker Compose** uses Docker Engine's Fluentd logging driver. The daemon
  connects to the bundled collector on `127.0.0.1:24224`. Set `OPENCCU_LOG_PORT`
  in `.env` if that port is occupied. The collector runs from the core image
  and writes to a 4 MiB tmpfs volume. Delivery is asynchronous and can drop
  messages during outages or overload. Use `docker compose logs` for CLI access.
- **Podman Quadlets** write CRI files directly with the `k8s-file` driver.
  Use `podman logs openccu-rfd` for container output and
  `journalctl --user -u openccu-rfd` for systemd events.

Deploy the matching image and service definitions together. The UI reads
the directory through a read-only mount. Only services in this stack feed
the collector. Treat the loopback receiver as local, unauthenticated input.

## Updating

Floating major tags (`:3`, `:0`, `:1`) receive nightly Debian security rebuilds.

- **Docker Compose:** pull the latest compose files and images, then recreate:
  ```sh
  git -C /opt/rootless-stack/openccu-lite pull
  docker compose pull && docker compose up -d   # include any -f override files you use
  ```
- **Podman Quadlets:** enable `systemctl --user enable --now podman-auto-update.timer` as `openccu-svc` (optionally with [Sigstore/Rekor enforcement](docs/host-setup.md#enforcing-sigstore-and-rekor-image-signatures)). To update unit files:
  ```sh
  git -C /opt/rootless-stack/openccu-lite pull
  # As openccu-svc, also refresh private pod files per docs/lan-pod.md:
  cp /opt/rootless-stack/openccu-lite/quadlet/*.container ~/.config/containers/systemd/
  cp /opt/rootless-stack/openccu-lite/systemd/* ~/.config/systemd/user/
  systemctl --user daemon-reload && systemctl --user restart openccu.service
  ```

---

## Documentation

| Guide | Contents |
| --- | --- |
| **[docs/radio-modules.md](docs/radio-modules.md)** | Driverless `bmcond` setup (dual-radio & HmIP-only), hardware matrix, multi-radio, `HB-RF-ETH`, `HM-CFG-USB-2`, LAN gateways, `hmlangw` |
| **[docs/home-assistant.md](docs/home-assistant.md)** | Optional Caddy proxy, `openccu-loom`, `openccu-logic`, and Home Assistant (`homematicip_local`) setup |
| **[docs/host-setup.md](docs/host-setup.md)** | Host firewall ports (`ufw` / `nftables`), Raspberry Pi GPIO UART, UEFI Secure Boot, non-APT distros, Sigstore/Rekor verification |
| **[docs/migration.md](docs/migration.md)** | Migrating from OpenCCU / RaspberryMatic / CCU3 (`.sbk` or `/usr/local`), HmIP adapter exchange, HA / Node-RED / ioBroker, rollback |
| **[docs/architecture.md](docs/architecture.md)** | Multi-container design, dynamic radio planning, security hardening, `libbindlo.so`, volume layout |
| **[docs/lan-pod.md](docs/lan-pod.md)** | Private LAN pod for Quadlet and Compose |

---

## License

Packaging, scripts, Quadlets, Compose files, and docs are [Apache-2.0](LICENSE). See [NOTICE](NOTICE) for third-party licenses (`occulited` GPL-3.0-only, `bmcond` GPL-2.0-or-later, `openccu-loom` Apache-2.0, `openccu-logic` MIT, eQ-3 OCCU components HMSL 2.0).
