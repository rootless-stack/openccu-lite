# rootless-stack / openccu-lite

[![images](https://github.com/rootless-stack/openccu-lite/actions/workflows/images.yml/badge.svg)](https://github.com/rootless-stack/openccu-lite/actions/workflows/images.yml)
[![check](https://github.com/rootless-stack/openccu-lite/actions/workflows/check.yml/badge.svg)](https://github.com/rootless-stack/openccu-lite/actions/workflows/check.yml)
[![upstream-submodules](https://github.com/rootless-stack/openccu-lite/actions/workflows/upstream-submodules.yml/badge.svg)](https://github.com/rootless-stack/openccu-lite/actions/workflows/upstream-submodules.yml)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

Rootless, multi-architecture (`linux/amd64`, `linux/arm64`, `linux/arm/v7`) container stack for [openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite) — a lean Homematic & Homematic IP central unit without ReGaHSS, running unprivileged with read-only root filesystems, zero Linux capabilities, and no `--privileged` container.

- **Deployment files:** [Podman Quadlets](quadlet/) ([optional Caddy, Loom & Logic](quadlet/optional/), [openccu.service](systemd/openccu.service)) · [Docker Compose](docker-compose.yml)
- **Supported protocols:** Homematic IP (`HmIP-RF`), Homematic IP Wired (`HmIPW-DRAP`), classic Homematic (`BidCoS-RF`), classic Homematic Wired (`HMW-LGW`), and heating groups (`VirtualDevices`)

### Container Images Built in This Repository

| Image | Architectures | Tags | Role |
| --- | --- | --- | --- |
| [`ghcr.io/rootless-stack/openccu-lite`](https://github.com/rootless-stack/openccu-lite/pkgs/container/openccu-lite) | `amd64`, `arm64`, `arm/v7` | `:3`, `:3.0`, `:3.0.2` | Core OpenCCU-Lite stack (`radio-init`, `multimacd`, `rfd`, `hmipserver`, `hs485d`, `hmlangw`, `occulited`) |
| [`ghcr.io/rootless-stack/openccu-loom`](https://github.com/rootless-stack/openccu-lite/pkgs/container/openccu-loom) | `amd64`, `arm64`, `arm/v7` | `:0`, `:0.126`, `:0.126.0` | Optional [OpenCCU-Loom](https://github.com/SukramJ/openccu-loom) bridge for Home Assistant (`Homematic(IP) Local` Loom backend / MQTT Discovery), REST/WebSocket, MCP, and Matter |
| [`ghcr.io/rootless-stack/openccu-logic`](https://github.com/rootless-stack/openccu-lite/pkgs/container/openccu-logic) | `amd64`, `arm64`, `arm/v7` | `:1`, `:1.0.0-rc.0` | Optional [Logic](https://git.openccu-lite.de/openccu-lite/lite-addon-logic) engine for CCU-style programs & system variables imported from `homematic.regadom` |

All three images are built from source in this repository and signed with Sigstore (keyless + org key) and Rekor transparency logs.

---

## Getting Started

### Step 1 — Prepare the Host

Local GPIO or USB radio modules (`RPI-RF-MOD`, `HM-MOD-RPI-PCB`, `HmIP-RFUSB`, `HB-RF-USB(-2)`, `HB-RF-ETH`) use the [piVCCU](https://github.com/alexreinert/piVCCU) kernel drivers (`pivccu-modules-dkms`).

> **No DKMS needed?** Skip step 1a if you only use LAN gateways (`HM-LGW`, `HMW-LGW`), `HM-CFG-USB-2`, or the experimental driverless `bmcond` drop-in ([openccu-hmipserver-bmcond.conf.example](quadlet/drop-ins/openccu-hmipserver-bmcond.conf.example) / [compose.bmcond.example.yml](compose.bmcond.example.yml)) — see [docs/radio-modules.md](docs/radio-modules.md).

#### 1a. Install `piVCCU` kernel drivers (Debian / Ubuntu / Raspberry Pi OS)

Run as `root`:

```sh
# Add the upstream piVCCU APT repository and verify its key fingerprint
# (expected: 2EE7 5239 FB96 1829 848D 0AA0 5412 30BA 05C3 8BC4)
install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://apt.pivccu.de/piVCCU/public.key -o /etc/apt/keyrings/pivccu.asc
gpg --show-keys --with-fingerprint /etc/apt/keyrings/pivccu.asc

echo 'deb [signed-by=/etc/apt/keyrings/pivccu.asc] https://apt.pivccu.de/piVCCU stable main' \
  >/etc/apt/sources.list.d/pivccu.list
apt-get update

# Install matching kernel headers + DKMS radio drivers
# (Raspberry Pi OS 64-bit: linux-headers-rpi-v8 on Pi 3/4, linux-headers-rpi-2712 on Pi 5)
apt-get install -y dkms "linux-headers-$(uname -r)" pivccu-modules-dkms
```

Using a **Raspberry Pi GPIO header module**, **UEFI Secure Boot**, or a **non-APT distribution** (Fedora/Arch/openSUSE)? See [docs/host-setup.md](docs/host-setup.md).

#### 1b. Create the unprivileged service user and device rules

Run as `root`:

```sh
git clone https://github.com/rootless-stack/openccu-lite /opt/rootless-stack/openccu-lite
R=/opt/rootless-stack/openccu-lite

useradd --create-home --home-dir /srv/openccu-svc --shell /usr/sbin/nologin openccu-svc
grep openccu-svc /etc/subuid /etc/subgid   # both must list a subordinate UID/GID range
loginctl enable-linger openccu-svc

# Load eq3_char_loop now and on boot
install -m 0644 "$R/host/modules-load.d/openccu-lite.conf" /etc/modules-load.d/
modprobe eq3_char_loop

# Grant openccu-svc group 0660 access to Homematic radio devices & real-time priority
install -m 0644 "$R/host/udev/60-openccu-lite-radio.rules" /etc/udev/rules.d/
udevadm control --reload-rules
udevadm trigger --subsystem-match=raw-uart --subsystem-match=eq3loop --subsystem-match=usb --subsystem-match=tty

install -m 0644 "$R/host/limits.d/90-openccu-svc.conf" /etc/security/limits.d/
systemctl restart "user@$(id -u openccu-svc).service" || true
```

---

### Step 2 — Deploy the Stack

Pick **Podman Quadlets** (recommended for systemd hosts) or **Docker Compose**. Only the containers required by your detected radio hardware start; unused daemons stay stopped automatically.

#### Option A: Rootless Podman Quadlets (Recommended)

1. Install the seccomp profile ([rootless-stack.json](https://github.com/rootless-stack/base/blob/main/seccomp/rootless-stack.json)) once as `root`:

   ```sh
   install -d -m 0755 /etc/containers/seccomp
   curl -fsSL https://raw.githubusercontent.com/rootless-stack/base/main/seccomp/rootless-stack.json \
     -o /etc/containers/seccomp/rootless-stack.json
   ```

2. Install and start the user units as `openccu-svc`:

   ```sh
   sudo -u openccu-svc -H -s
   export XDG_RUNTIME_DIR="/run/user/$(id -u)"
   cd ~ && umask 077
   R=/opt/rootless-stack/openccu-lite

   mkdir -p config data .config/containers/systemd .config/systemd/user
   cp "$R/config/env.example" config/env   # edit TZ if needed
   cp "$R/quadlet/"*.container .config/containers/systemd/
   cp "$R/systemd/"* .config/systemd/user/

   systemctl --user daemon-reload
   systemctl --user enable --now openccu.service
   systemctl --user status 'openccu*'
   ```

#### Option B: Docker Compose

```sh
cd /opt/rootless-stack/openccu-lite
cp config/env.example .env
# Edit .env: set OPENCCU_UID, OPENCCU_GID, and OPENCCU_RADIO_GID to `id openccu-svc`
# and set OPENCCU_DATA_DIR=/srv/openccu-svc/data

mkdir -p /srv/openccu-svc/data
chown openccu-svc:openccu-svc /srv/openccu-svc/data

docker compose up -d
docker compose ps
```

---

### Step 3 — Put a Reverse Proxy in Front & Log In

`occulited` binds strictly to `127.0.0.1:8183`. Either use the bundled optional Caddy Quadlet ([quadlet/optional/openccu-caddy.container](quadlet/optional/openccu-caddy.container) — binds `:80` and optionally self-signed `:443`, see [docs/home-assistant.md](docs/home-assistant.md#part-1--optional-caddy-reverse-proxy-openccu-caddy)), or expose it over HTTPS through your existing reverse proxy (Caddy, Nginx, or Traefik), ensuring long-lived event streams (`lite-rpc`) are not buffered. Example Caddyfile for an external Caddy:

```caddyfile
ccu.home.example {
    reverse_proxy 127.0.0.1:8183 {
        flush_interval -1
    }
}
```

Open `http://<host>` or `https://ccu.home.example` in your browser to create the administrator account and accept the HMSL 2.0 license prompt. *(Tip: add your proxy's IP to `auth.trusted_proxies` in `data/etc/occulite/occulited.json` so login rate-limiting sees real client IPs.)*

Using **Home Assistant** or migrating CCU programs? See [docs/home-assistant.md](docs/home-assistant.md) to deploy the optional [openccu-loom](quadlet/optional/openccu-loom.container) and [openccu-logic](quadlet/optional/openccu-logic.container) Quadlets, and [docs/host-setup.md](docs/host-setup.md#host-firewall-configuration) for required host firewall ports.

---

## Tags & Updating

| Tag | Tracks | Recommended Use |
| --- | --- | --- |
| `ghcr.io/rootless-stack/openccu-lite:3` | Latest `3.x` release + nightly Debian security rebuilds | Default (`AutoUpdate=registry` / Raspberry Pis) |
| `ghcr.io/rootless-stack/openccu-lite:3.0` | Latest `3.0.x` patch release | Pinning to a minor series |
| `ghcr.io/rootless-stack/openccu-lite:3.0.2` | Exact upstream `openccu-lite` version | Strict version pinning |
| `ghcr.io/rootless-stack/openccu-loom:0` | Latest `0.x` OpenCCU-Loom (`amd64`/`arm64`/`arm/v7`) | Optional Home Assistant bridge (`AutoUpdate=registry`) |
| `ghcr.io/rootless-stack/openccu-logic:1` | Latest `1.x` Logic addon (`amd64`/`arm64`/`arm/v7`) | Optional CCU programs & system variables (`AutoUpdate=registry`) |

- **Automatic image updates (Podman):** run `systemctl --user enable --now podman-auto-update.timer` as `openccu-svc` (optionally enforce Sigstore/Rekor signatures first — see [docs/host-setup.md](docs/host-setup.md#enforcing-sigstore-and-rekor-image-signatures)).
- **Updating unit files:**
  ```sh
  git -C /opt/rootless-stack/openccu-lite pull
  # As openccu-svc:
  cp /opt/rootless-stack/openccu-lite/quadlet/*.container ~/.config/containers/systemd/
  cp /opt/rootless-stack/openccu-lite/systemd/* ~/.config/systemd/user/
  systemctl --user daemon-reload && systemctl --user restart openccu.service
  ```

---

## Documentation

| Guide | Contents |
| --- | --- |
| **[docs/home-assistant.md](docs/home-assistant.md)** | Optional Caddy reverse proxy (`:80` / self-signed `:443`), optional `openccu-loom` and `openccu-logic` Quadlets, pairing with `occulited`, and Home Assistant (`Homematic(IP) Local`) setup |
| **[docs/radio-modules.md](docs/radio-modules.md)** | Hardware support matrix, multiple radio modules, `HM-CFG-USB-2`, `HB-RF-ETH`, LAN gateways, `hmlangw` mode, and experimental driverless `bmcond` mode |
| **[docs/host-setup.md](docs/host-setup.md)** | Host firewall ports (`ufw` / `nftables`), Raspberry Pi GPIO UART configuration, UEFI Secure Boot (MOK), non-APT distributions, and Sigstore / Rekor signature enforcement |
| **[docs/migration.md](docs/migration.md)** | Migrating from OpenCCU / RaspberryMatic / CCU3 (`.sbk` import or volume copy), HmIP adapter exchange, Home Assistant (`OpenCCU-Loom`), Node-RED, ioBroker, and rollback |
| **[docs/architecture.md](docs/architecture.md)** | Multi-container architecture, dynamic radio planning, rootless security posture, `libbindlo.so` loopback shims, and volume layout |

---

## License

All packaging, scripts, Quadlet units, Docker Compose definitions, and documentation in this repository are licensed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for third-party attributions (`occulited` under GPL-3.0-only, optional `bmcond` under GPL-2.0-or-later, optional `openccu-loom` under Apache-2.0, optional `openccu-logic` under MIT, and eQ-3 OCCU components fetched at build time under HMSL 2.0).
