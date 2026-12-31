# Radio Modules & Hardware Matrix

`openccu-radio-init` runs `occulited radio run` on every stack start, probing all visible radio devices and writing the active plan to `/run/occulite/radio/plan.json` (inspectable under **System → Interfaces → Connections** in the Web UI).

Only the daemons required by your hardware and settings start; unused daemons stay stopped.

## Supported Hardware Overview

| Hardware | Radio Protocols | Host Kernel Driver | Device Node | Daemons Started |
| --- | --- | --- | --- | --- |
| **RPI-RF-MOD** on Raspberry Pi GPIO | BidCoS-RF + HmIP-RF | `pivccu-modules-raspberrypi` + `pivccu-modules-dkms` (`generic_raw_uart`, `eq3_char_loop`) | `/dev/raw-uart` | `multimacd`, `rfd`, `hmipserver` (`HMIPServer.jar`) |
| **HM-MOD-RPI-PCB** on Raspberry Pi GPIO | BidCoS-RF + HmIP-RF | `pivccu-modules-raspberrypi` + `pivccu-modules-dkms` (`generic_raw_uart`, `eq3_char_loop`) | `/dev/raw-uart` | `multimacd` (required even for HmIP-only), `rfd`, `hmipserver` |
| **HB-RF-USB** / **HB-RF-USB-2** (+ RPI-RF-MOD or HM-MOD-RPI-PCB) | BidCoS-RF + HmIP-RF | `pivccu-modules-dkms` (`hb_rf_usb` / `hb_rf_usb_2`, `generic_raw_uart`, `eq3_char_loop`) | `/dev/raw-uart*` | `multimacd`, `rfd`, `hmipserver` |
| **HmIP-RFUSB** (dual firmware `4.x`) | BidCoS-RF + HmIP-RF | `pivccu-modules-dkms` (`generic_raw_uart` binds `1b1f:c020`, `eq3_char_loop`) | `/dev/raw-uart*` | `multimacd`, `rfd`, `hmipserver` |
| **HmIP-RFUSB-TK** or **HmIP-RFUSB** (`< 4.0` HmIP-only firmware) | HmIP-RF only | `pivccu-modules-dkms` (`generic_raw_uart`) or `cp210x` | `/dev/raw-uart*` | `hmipserver` directly (no `multimacd`, no `rfd`) |
| **HM-CFG-USB-2** (`1b1f:c00f`) | BidCoS-RF only | None (`libusb` via udev rule) | `/dev/bus/usb/*` | `rfd` (+ `HMServer.jar` if no HmIP module) |
| **HB-RF-ETH** (+ RPI-RF-MOD or HM-MOD-RPI-PCB) | BidCoS-RF + HmIP-RF | `pivccu-modules-dkms` (`hb_rf_eth`, `generic_raw_uart`, `eq3_char_loop`) | `/dev/raw-uart*` | `multimacd`, `rfd`, `hmipserver` |
| **HM-LGW-O-TW-W-EU** / **HM-CFG-LAN** | BidCoS-RF (LAN) | None (TCP over `Network=host`) | none | `rfd` |
| **HMW-LGW-O-DR-GS-EU** | BidCoS-Wired RS485 (LAN) | None (TCP over `Network=host`) | none | `hs485d` |
| **HmIP-HAP** / **HmIPW-DRAP** | HmIP-RF / HmIP-Wired (LAN) | None (UDP/TCP over `Network=host`; requires an HmIP local module for key/routing) | via HmIP module | `hmipserver` (`HMIPServer.jar`) |
| **No radio (`HmIP=none`, `BidCoS=none`)** | VirtualDevices only | None | none | `hmipserver` (`HMServer.jar`), `occulited` |

---

## Hardware-Specific Configuration

### Multiple Radio Modules (e.g. GPIO + `HB-RF-USB-2` or `HmIP-RFUSB`)

When two raw-uart devices exist (`/dev/raw-uart` and `/dev/raw-uart1`), expose both to `openccu-radio-init`, `openccu-multimacd`, and `openccu-hmipserver`:

- **Quadlet drop-in** (`~/.config/containers/systemd/openccu-radio-init.container.d/devices.conf`, and matching drop-ins for `openccu-multimacd` / `openccu-hmipserver`):

```ini
[Container]
AddDevice=/dev/raw-uart1:/dev/raw-uart1
```

- **Docker Compose** (`compose.override.yml`):

```yaml
services:
  radio-init:
    devices:
      - /dev/raw-uart1:/dev/raw-uart1
  multimacd:
    devices:
      - /dev/raw-uart1:/dev/raw-uart1
  hmipserver:
    devices:
      - /dev/raw-uart1:/dev/raw-uart1
```

Then select which module serves HmIP-RF and BidCoS-RF under **System → Interfaces → Connections** in the Web UI and restart the stack.

### Direct HmIP-Only Module (`HmIP-RFUSB-TK` or `HmIP=direct`, `BidCoS=none`)

When `multimacd` is skipped, `hmipserver` opens `/dev/raw-uart` directly instead of `/dev/mmd_hmip`. Override `AddDevice=` on `openccu-hmipserver`:

- **Quadlet drop-in** (`~/.config/containers/systemd/openccu-hmipserver.container.d/devices.conf`):

```ini
[Container]
AddDevice=
AddDevice=/dev/raw-uart:/dev/raw-uart
```

### `HM-CFG-USB-2` (Classic BidCoS USB Adapter, `1b1f:c00f`)

`host/udev/60-openccu-lite-radio.rules` already grants `openccu-svc` `0660` access to `1b1f:c00f`. Expose `/dev/bus/usb` to `openccu-radio-init` and `openccu-rfd`:

- **Quadlet drop-ins** (`openccu-radio-init.container.d/usb.conf` and `openccu-rfd.container.d/usb.conf`):

```ini
[Container]
Volume=/dev/bus/usb:/dev/bus/usb
```

If you have no `multimacd` / `/dev/mmd_bidcos`, clear `AddDevice=` before adding `/dev/bus/usb` in `openccu-rfd.container.d/usb.conf`.

### `HB-RF-ETH` (Ethernet Radio Carrier)

Because rootless containers cannot `modprobe` kernel modules or write to `/sys/class/hb-rf-eth/hb-rf-eth/connect`, configure the host kernel module directly:

```sh
sudo cp /opt/rootless-stack/openccu-lite/host/modprobe.d/hb_rf_eth.conf.example \
  /etc/modprobe.d/hb_rf_eth.conf
# Edit /etc/modprobe.d/hb_rf_eth.conf and set connect=<HB-RF-ETH-IP>
sudo sed -i 's/^# hb_rf_eth$/hb_rf_eth/' /etc/modules-load.d/openccu-lite.conf
sudo modprobe hb_rf_eth
```

Once connected, the host exposes `/dev/raw-uart*` automatically and `openccu-radio-init` detects the attached `RPI-RF-MOD` or `HM-MOD-RPI-PCB` identically to a local GPIO module.

### LAN-Gateway-Only or Radioless Setup (`HM-LGW`, `HMW-LGW`, `VirtualDevices`)

If the host has no `/dev/raw-uart` or `/dev/eq3loop` device:

1. Clear `AddDevice=` in drop-ins for `openccu-radio-init`, `openccu-rfd`, and `openccu-hmipserver` (or remove the `devices:` entries in `compose.override.yml`).
2. To run `VirtualDevices` alone (`HMServer.jar` without an HmIP module), set `occulite.hmip.adapter=none` in `data/etc/config/crRFD/hmip_user.conf` (or via **System → Interfaces → Connections**).
3. Configure `HM-LGW-O-TW-W-EU` and `HMW-LGW-O-DR-GS-EU` under **System → Interfaces → LAN devices** in the Web UI, then restart the stack (`systemctl --user restart openccu.service` or `docker compose down && docker compose up -d`) so `rfd` and `hs485d` pick up the new gateways.

### BidCoS LAN-Gateway Mode (`/usr/local/HMLGW`)

To run this host as a BidCoS LAN gateway for another CCU, create the empty marker file `data/HMLGW` (mounted at `/usr/local/HMLGW`) and restart the stack (with `--profile langw` in Docker Compose). `openccu-radio-init` will enable `multimacd` and `hmlangw` only, leaving `rfd`, `hmipserver`, and `hs485d` disabled.

### Experimental: Driverless HmIP via `bmcond` (No Host DKMS)

On hosts where installing `pivccu-modules-dkms` is not possible (for example Synology/TrueNAS, immutable Linux, or managed Docker hosts), the image bundles [tostmann/bmcond](https://github.com/tostmann/bmcond) (`busmatic-concentrator`) as an **experimental** userspace transport for **HmIP-only** setups (`HB-RF-ETH` over UDP or `HmIP-RFUSB` / `HB-RF-USB(-2)` over `libusb`).

- **Limitations:** Zero-DKMS mode here is HmIP-only because `HMIPServer` opens `bmcond`'s PTY directly without `multimacd` ([bmcond: HMIPServer without multimacd](https://github.com/tostmann/bmcond#hmipserver-without-multimacd)); `bmcond` itself can also bridge BidCoS-RF in front of `multimacd`, but `multimacd` still requires the host `eq3_char_loop` kernel module. No Raspberry Pi GPIO reset pin on plain UART (`-t`), and not yet long-term soak-tested with `HMIPServer.jar`. With `--start-app` (bmcond `>= 2026.12.1`), `HM-MOD-RPI-PCB` on `HB-RF-ETH` is supported when flashed with `DualCoPro_App` firmware (the original `Co_CPU_App` firmware does not expose the PTY and will time out after 30 s).
- **USB adapters (`libusb`):** `HmIP-RFUSB` uses `-U 1b1f:c020`, `HB-RF-USB` uses `-U 0403:6f70 --start-app`, and `HB-RF-USB-2` uses `-U 10c4:8c07 --start-app` (all covered by `host/udev/60-openccu-lite-radio.rules`). Use `Volume=/dev/bus/usb:/dev/bus/usb` in Podman Quadlets (and bind-mount `/dev/bus/usb` with `device_cgroup_rules: ["c 189:* rw"]` in Docker Compose) rather than `AddDevice=` / `devices:`, so USB re-enumeration after a port reset or replug recovers automatically.
- **Security:** `run-hmipserver.sh` forces `BMCOND_API_BIND=127.0.0.1` so `bmcond`'s unauthenticated `:9126` admin/flash API never binds to `0.0.0.0`.
- **Quadlet drop-ins:** follow the [driverless installation table](../README.md#driverless-hmip-mode-via-bmcond-no-host-dkms--experimental). Clear the device mapping on both radio-init and rfd so a configured LAN gateway can start rfd without `/dev/mmd_bidcos`.
- **Docker Compose:** layer [compose.bmcond.example.yml](../compose.bmcond.example.yml) on top of `docker-compose.yml`:
  ```sh
  BMCOND_ARGS="-E 192.0.2.50 --start-app" docker compose -f docker-compose.yml -f compose.bmcond.example.yml up -d
  ```

### Experimental dual radio with bmcond

The feature image uses native Unix sockets from
[bmcond 2026.12.3](https://github.com/tostmann/bmcond/releases/tag/2026.12.3)
to serve BidCoS-RF and HmIP-RF together. The module must run `DualCoPro_App`.
Stop any previous owner of the module first. Keep the existing
`/usr/local` data, including rfd's keys, address and device files. Back it
up before switching. LAN-gateway responder mode (`HMLGW`) is incompatible.

#### Docker Compose

From the checkout, set the normal data directory and UID/GID in `.env`,
then build the feature image. This example uses HB-RF-ETH. Replace the
address with your adapter's address.

```sh
export OPENCCU_IMAGE=localhost/openccu-lite:bmcond-dual
docker build -t "$OPENCCU_IMAGE" -f dockerfiles/openccu-lite/Dockerfile .
export BMCOND_ARGS="-E 192.0.2.50"
docker compose -f docker-compose.yml -f compose.bmcond-dual.example.yml up -d
```

Use the dual override alone with the base file. For private RPC networking
append `-f compose.lan.yml` before `up`. For GPIO or USB add a local override
after the dual file. Only the `bmcond` service needs the physical device.
For Pi 5 GPIO use `BMCOND_ARGS="-t /dev/ttyAMA0"` and the following mapping.

```yaml
services:
  bmcond:
    devices: ["/dev/ttyAMA0:/dev/ttyAMA0"]
```

For HB-RF-USB use `BMCOND_ARGS="-U 0403:6f70"` and the following mapping
instead. Restrict host device access with udev and the radio group.

```yaml
services:
  bmcond:
    volumes:
      - /dev/bus/usb:/dev/bus/usb
    device_cgroup_rules: ["c 189:* rw"]
```

#### Podman Quadlet

Use the same feature image for all core units. If building locally, build
with Podman as the stack owner and override `Image=` in those units.
Install [openccu-bmcond.container](../quadlet/optional/openccu-bmcond.container)
alongside the standard units. Set its `BMCOND_ARGS` and, for local adapters,
add `AddDevice=/dev/ttyAMA0` or `Volume=/dev/bus/usb:/dev/bus/usb` as appropriate.
Install the three dual examples from [drop-ins](../quadlet/drop-ins/) under
`~/.config/containers/systemd` as follows.

| Source | Destination |
| --- | --- |
| `openccu-radio-init-dual.conf.example` | `openccu-radio-init.container.d/dual.conf` |
| `openccu-rfd-dual.conf.example` | `openccu-rfd.container.d/dual.conf` |
| `openccu-hmipserver-dual.conf.example` | `openccu-hmipserver.container.d/dual.conf` |

Remove any HmIP-only bmcond drop-in first. Run `systemctl --user daemon-reload`
and restart `openccu.service`.

#### Readiness and recovery

The backend starts the application itself. Supply transport options only,
without `--start-app`, `--raw-uart`, `--bidcos` or `--hmip`. The control API
is disabled. The backend publishes two owner-only stream sockets under
`/var/bmcond` once the module supports both protocols. Each client uses a
private PTY under `/tmp/radio`. No client shares the backend's devpts mount.
With `BMCOND_DUAL=1`, radio-init sets `RADIO_BACKEND=external` for occulited.
The UI shows “External radio” and `multimacd` stays disabled. Otherwise
radio-init selects `auto` for normal hardware detection.

The shared backend passes its startup probe when at least one of its two
socket paths exists and appears as a listening stream in Linux
`/proc/net/unix`. The probe never connects. Check the two clients separately
to confirm both ports are usable. Each launcher waits up to 30 seconds for
its own socket path, then the [bridge](../src/uds-pty-bridge/) allows up to
30 seconds to connect once the daemon opens the PTY. The client probe
requires live processes, a matching bridge session PID and daemon readiness.
If a daemon leaves its PTY disconnected for 120 seconds, the supervisor
fails so Compose and Quadlet can start it again.

A backend disconnect, observed socket replacement or blocked write beyond
the bridge limits fails the affected client session. The supervisor exits
with failure so the container manager starts a fresh client. A quiet
connection remains valid. A radio reset that preserves the socket and a
backend that silently accepts commands are invisible to transport checks.
Check both radio interfaces and a real command on each after a restart.
To roll back, stop the stack, remove the dual override or optional unit and
its drop-ins, restore the previous radio configuration and start the stack.
