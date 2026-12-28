# rootless-stack / openccu-lite

- **Container image:** [`ghcr.io/rootless-stack/openccu-lite:3`](https://github.com/rootless-stack/openccu-lite/pkgs/container/openccu-lite) (`linux/amd64` & `linux/arm64`) — tracks the floating `:3` major tag for automatic updates; minor (`:3.0`) and exact upstream release tags (e.g. `:3.0.2`) are published alongside it.
- **Deployment files:** [Podman Quadlets](quadlet/) (with [openccu.service](systemd/openccu.service)) and [docker-compose.yml](docker-compose.yml).
- **Prerequisites:** host radio kernel modules (`pivccu-modules-dkms`) when using local GPIO/USB/`HB-RF-ETH` radio hardware. [rootless-stack/base](https://github.com/rootless-stack/base) is **optional** (only its seccomp profile and optional Sigstore verification files are used by Quadlets; Docker Compose is completely standalone).

Rootless, multi-architecture (`linux/amd64` and `linux/arm64`) container stack for [openccu-lite](https://git.openccu-lite.de/openccu-lite/openccu-lite) — a Homematic / Homematic IP CCU without ReGaHSS, running strictly unprivileged with `DropCapability=ALL`, `NoNewPrivileges=true`, read-only root filesystems, and no `--privileged` container or `/sbin/init`.

Supports **all Homematic radio families**: Homematic IP (`HmIP-RF`), Homematic IP Wired (`HmIP-Wired` via `HmIPW-DRAP`), classic Homematic (`BidCoS-RF` via local radio, `HM-CFG-USB-2`, or `HM-LGW`), classic Homematic Wired (`BidCoS-Wired` via `HMW-LGW`), `VirtualDevices` (heating groups), and optional BidCoS LAN-gateway mode (`hmlangw`).

| Container | Runs as | Network | Purpose |
| --- | --- | --- | --- |
| `openccu-radio-init` | `openccu-svc` (keep-id, oneshot) | host | Applies staged restores/resets; runs `occulited radio run` to detect hardware & render configs |
| `openccu-multimacd` | `openccu-svc` (keep-id) | none | UART multiplexer (`/dev/raw-uart*` + `/dev/eq3loop` → `/dev/mmd_hmip`, `/dev/mmd_bidcos`) |
| `openccu-rfd` | `openccu-svc` (keep-id) | host | BidCoS-RF daemon (`127.0.0.1:32001`, local radio / `HM-CFG-USB-2` / `HM-LGW`) |
| `openccu-hmipserver` | `openccu-svc` (keep-id) | host | `HMIPServer.jar` (`HmIP-RF` + `HmIP-Wired` + `VirtualDevices`) or `HMServer.jar` (`VirtualDevices` only) |
| `openccu-hs485d` | `openccu-svc` (keep-id) | host | BidCoS-Wired RS485 daemon (`HMW-LGW-O-DR-GS-EU`) |
| `openccu-hmlangw` | `openccu-svc` (keep-id) | host | Optional BidCoS LAN-gateway mode (only active when `/usr/local/HMLGW` exists) |
| `openccu-occulited` | `openccu-svc` (keep-id) | host | Web UI, metadata store, backup/restore, system API, and `lite-rpc` (`127.0.0.1:8183`) |

Daemons not required by your connected hardware are skipped automatically (`ConditionPathExists=` in Quadlets; clean `exit 0` under `restart: on-failure` in Docker Compose).

`openccu-hmipserver` preloads `libbindlo.so`, which confines its HTTP port (`39292`) to loopback and redirects loopback `127.0.0.1:80` session checks (`/api/homematic.cgi`) directly to `occulited` on `127.0.0.1:8183` — no port-80 proxy rule is required on the host.

## Host Prerequisites (DKMS Kernel Modules, udev & RT Priority)

Local radio modules (GPIO header, `HB-RF-USB(-2)`, `HmIP-RFUSB`, `HB-RF-ETH`) require host kernel drivers from [piVCCU](https://github.com/alexreinert/piVCCU) (`generic_raw_uart`, `eq3_char_loop`, and board-specific UART/USB/ETH drivers). LAN-gateway-only setups (`HM-LGW`, `HMW-LGW`, `HmIP-HAP`, `HmIPW-DRAP`) and `HM-CFG-USB-2` do not need DKMS modules.

> **Experimental driverless HmIP (`bmcond`, no host DKMS):** On hosts where DKMS kernel modules cannot be installed (e.g. NAS or immutable Linux), an optional drop-in ([openccu-hmipserver-bmcond.conf.example](quadlet/drop-ins/openccu-hmipserver-bmcond.conf.example)) and Compose override ([compose.bmcond.example.yml](compose.bmcond.example.yml)) run `bmcond` in-container for **HmIP-only** `HB-RF-ETH` or `HmIP-RFUSB` setups. See [docs/radio-modules.md](docs/radio-modules.md#experimental-driverless-hmip-via-bmcond-no-host-dkms) for details and limitations.

See [docs/radio-modules.md](docs/radio-modules.md) for the complete hardware matrix (GPIO, USB sticks, `HB-RF-USB`, `HB-RF-ETH`, and LAN gateways).

### 1. Install piVCCU kernel modules (Debian / Ubuntu / Raspberry Pi OS)

Follow the upstream [piVCCU APT repository](https://github.com/alexreinert/piVCCU) setup as `root`:

```sh
# 1. Fetch the upstream piVCCU repository signing key and verify its fingerprint
#    (expected: 2EE7 5239 FB96 1829 848D 0AA0 5412 30BA 05C3 8BC4)
install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://apt.pivccu.de/piVCCU/public.key -o /etc/apt/keyrings/pivccu.asc
gpg --show-keys --with-fingerprint /etc/apt/keyrings/pivccu.asc

# 2. Add the APT repository
echo 'deb [signed-by=/etc/apt/keyrings/pivccu.asc] https://apt.pivccu.de/piVCCU stable main' \
  >/etc/apt/sources.list.d/pivccu.list
apt-get update

# 3. Install matching kernel headers and DKMS radio modules
#    - Debian/Ubuntu amd64: linux-headers-amd64 (Debian) or linux-headers-generic (Ubuntu)
#    - Raspberry Pi OS 64-bit: linux-headers-rpi-v8 (Pi 3/4) or linux-headers-rpi-2712 (Pi 5)
apt-get install -y dkms "linux-headers-$(uname -r)" pivccu-modules-dkms
```

**Raspberry Pi GPIO header (`RPI-RF-MOD` / `HM-MOD-RPI-PCB`) only:**

```sh
apt-get install -y pivccu-modules-raspberrypi
```

Ensure the hardware UART is enabled and free of the serial console in `/boot/firmware/config.txt` (`enable_uart=1`, plus `dtoverlay=miniuart-bt` or `dtoverlay=disable-bt` on Pi 3/4) and remove `console=serial0,115200` from `/boot/firmware/cmdline.txt`, then reboot.

**Other Linux distributions / UEFI Secure Boot:**

- On non-APT distributions (Fedora, Arch, openSUSE), build and install the kernel modules from `vendor/openccu-lite`'s pinned piVCCU tree (`https://git.openccu-lite.de/openccu-lite/piVCCU.git`, directory `kernel/`).
- On UEFI Secure Boot hosts (common on `x86_64`), enroll your DKMS Machine Owner Key (MOK) via `mokutil --import /var/lib/dkms/mok.pub` so the kernel loads `generic_raw_uart.ko` and `eq3_char_loop.ko`.

### 2. Create `openccu-svc` and install host udev, module, and RT configs

As `root`:

```sh
R=/opt/rootless-stack/openccu-lite

useradd --create-home --home-dir /srv/openccu-svc --shell /usr/sbin/nologin openccu-svc
grep openccu-svc /etc/subuid /etc/subgid   # both must list a range for Podman
loginctl enable-linger openccu-svc

# Load eq3_char_loop at boot (and load it now)
install -m 0644 "$R/host/modules-load.d/openccu-lite.conf" /etc/modules-load.d/
modprobe eq3_char_loop

# Optional: HB-RF-ETH Ethernet radio carrier
# cp "$R/host/modprobe.d/hb_rf_eth.conf.example" /etc/modprobe.d/hb_rf_eth.conf
# (edit IP address, uncomment hb_rf_eth in /etc/modules-load.d/openccu-lite.conf, modprobe hb_rf_eth)

# Grant openccu-svc group 0660 access to all Homematic radio device nodes
install -m 0644 "$R/host/udev/60-openccu-lite-radio.rules" /etc/udev/rules.d/
udevadm control --reload-rules
udevadm trigger --subsystem-match=raw-uart --subsystem-match=eq3loop --subsystem-match=usb --subsystem-match=tty

# Allow rootless multimacd to elevate its radio threads to SCHED_RR
install -m 0644 "$R/host/limits.d/90-openccu-svc.conf" /etc/security/limits.d/
systemctl restart "user@$(id -u openccu-svc).service" || true
```

## Setup: Rootless Podman Quadlets (Recommended)

The shipped Quadlets reference `/etc/containers/seccomp/rootless-stack.json` from [rootless-stack/base](https://github.com/rootless-stack/base/blob/main/seccomp/rootless-stack.json). Install it once as `root` (either from a local `rootless-stack/base` clone or directly):

```sh
# Option A: from a rootless-stack/base clone
# install -D -m 0644 /opt/rootless-stack/base/seccomp/rootless-stack.json \
#   /etc/containers/seccomp/rootless-stack.json

# Option B: standalone download (without cloning rootless-stack/base)
install -d -m 0755 /etc/containers/seccomp
curl -fsSL https://raw.githubusercontent.com/rootless-stack/base/main/seccomp/rootless-stack.json \
  -o /etc/containers/seccomp/rootless-stack.json
```

Then switch to `openccu-svc`:

```sh
sudo -u openccu-svc -H -s
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
cd ~ && umask 077
R=/opt/rootless-stack

mkdir -p config data .config/containers/systemd .config/systemd/user
cp "$R/openccu-lite/config/env.example" config/env   # edit TZ if needed
cp "$R/openccu-lite/quadlet/"* .config/containers/systemd/
cp "$R/openccu-lite/systemd/"* .config/systemd/user/

systemctl --user daemon-reload
systemctl --user enable --now openccu.service
systemctl --user status 'openccu*'
```

### Optional: Sigstore / Rekor image signature verification & auto-updates

Images under `ghcr.io/rootless-stack/` are signed with both keyless OIDC and the org key and logged in Rekor. To make Podman enforce signatures on every pull and auto-update (see [rootless-stack/base: Signed images and automatic updates](https://github.com/rootless-stack/base#signed-images-and-automatic-updates)), copy [policy.json](https://github.com/rootless-stack/base/blob/main/containers/policy.json) and [registries.d/rootless-stack.yaml](https://github.com/rootless-stack/base/blob/main/containers/registries.d/rootless-stack.yaml) (referencing [cosign.pub](https://github.com/rootless-stack/base/blob/main/sigstore/cosign.pub) and [rekor.pub](https://github.com/rootless-stack/base/blob/main/sigstore/rekor.pub)) as `openccu-svc`:

```sh
mkdir -p ~/.config/containers/registries.d
cp /opt/rootless-stack/base/containers/policy.json ~/.config/containers/
cp /opt/rootless-stack/base/containers/registries.d/* ~/.config/containers/registries.d/
```

Or verify an image manually with `cosign`:

```sh
cosign verify ghcr.io/rootless-stack/openccu-lite:3 \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity https://github.com/rootless-stack/.github/.github/workflows/promote-image.yml@refs/heads/main \
  --certificate-github-workflow-repository rootless-stack/openccu-lite
```

Optional automatic updates:

```sh
systemctl --user enable --now podman-auto-update.timer
```

If your host uses non-default devices (for example `/dev/raw-uart1`, `HM-CFG-USB-2` on `/dev/bus/usb`, or a radioless setup without `/dev/raw-uart`), add a systemd drop-in under `~/.config/containers/systemd/<unit>.container.d/devices.conf` instead of editing the shipped units — see [docs/radio-modules.md](docs/radio-modules.md).

## Setup: Docker Compose

After completing the host prerequisites above:

```sh
cd /opt/rootless-stack/openccu-lite
cp config/env.example .env
# Set OPENCCU_UID, OPENCCU_GID, and OPENCCU_RADIO_GID to match `id openccu-svc`
# and OPENCCU_DATA_DIR to a directory owned by openccu-svc:openccu-svc
mkdir -p /srv/openccu-svc/data
chown openccu-svc:openccu-svc /srv/openccu-svc/data

docker compose up -d
docker compose ps
```

To enable BidCoS LAN-gateway mode (`/usr/local/HMLGW`), include the `langw` profile:

```sh
docker compose --profile langw up -d
```

## Reverse Proxy (Web UI & `lite-rpc`)

`occulited` binds strictly to loopback (`127.0.0.1:8183`). Put your TLS reverse proxy in front of it, for example in Caddy:

```caddyfile
ccu.home.example {
    reverse_proxy 127.0.0.1:8183
}
```

## Migrating from OpenCCU / RaspberryMatic / CCU3

See [docs/migration.md](docs/migration.md) for step-by-step instructions covering `.sbk` backup import, in-place container volume migration, HmIP adapter exchange, reconnecting Home Assistant (`OpenCCU-Loom`), Node-RED, and ioBroker, and rolling back.

## Updating

```sh
git -C /opt/rootless-stack/openccu-lite pull
# As openccu-svc:
cp /opt/rootless-stack/openccu-lite/quadlet/* ~/.config/containers/systemd/
cp /opt/rootless-stack/openccu-lite/systemd/* ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user restart openccu.service
```

## License

Packaging, scripts, Quadlets, Docker Compose files, and documentation in this repository are licensed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for third-party attributions (`occulited` GPL-3.0-only and eQ-3 OCCU components fetched at build time under HMSL 2.0).
