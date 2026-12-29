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
3. Configure `HM-LGW-O-TW-W-EU` and `HMW-LGW-O-DR-GS-EU` under **System → Interfaces → LAN devices** in the Web UI, then restart the stack (`systemctl --user restart openccu.service` or `docker compose restart`) so `rfd` and `hs485d` pick up the new gateways.

### BidCoS LAN-Gateway Mode (`/usr/local/HMLGW`)

To run this host as a BidCoS LAN gateway for another CCU, create the empty marker file `data/HMLGW` (mounted at `/usr/local/HMLGW`) and restart the stack (with `--profile langw` in Docker Compose). `openccu-radio-init` will enable `multimacd` and `hmlangw` only, leaving `rfd`, `hmipserver`, and `hs485d` disabled.

### Experimental: Driverless HmIP via `bmcond` (No Host DKMS)

On hosts where installing `pivccu-modules-dkms` is not possible (for example Synology/TrueNAS, immutable Linux, or managed Docker hosts), the image bundles [tostmann/bmcond](https://github.com/tostmann/bmcond) (`busmatic-concentrator`) as an **experimental** userspace transport for **HmIP-only** setups (`HB-RF-ETH` over UDP or `HmIP-RFUSB` / `HB-RF-USB(-2)` over `libusb`).

- **Limitations:** Zero-DKMS mode here is HmIP-only because `HMIPServer` opens `bmcond`'s PTY directly without `multimacd` ([bmcond: HMIPServer without multimacd](https://github.com/tostmann/bmcond#hmipserver-without-multimacd)); `bmcond` itself can also bridge BidCoS-RF in front of `multimacd`, as described in [experimental multimacd UDS](#experimental-multimacd-uds). No Raspberry Pi GPIO reset pin on plain UART (`-t`), and not yet long-term soak-tested with `HMIPServer.jar`. With `--start-app` (bmcond `>= 2026.12.1`), `HM-MOD-RPI-PCB` on `HB-RF-ETH` is supported when flashed with `DualCoPro_App` firmware (the original `Co_CPU_App` firmware does not expose the PTY and will time out after 30 s).
- **USB adapters (`libusb`):** `HmIP-RFUSB` uses `-U 1b1f:c020`, `HB-RF-USB` uses `-U 0403:6f70 --start-app`, and `HB-RF-USB-2` uses `-U 10c4:8c07 --start-app` (all covered by `host/udev/60-openccu-lite-radio.rules`). Use `Volume=/dev/bus/usb:/dev/bus/usb` in Podman Quadlets (and bind-mount `/dev/bus/usb` with `device_cgroup_rules: ["c 189:* rw"]` in Docker Compose) rather than `AddDevice=` / `devices:`, so USB re-enumeration after a port reset or replug recovers automatically.
- **Security:** `run-hmipserver.sh` forces `BMCOND_API_BIND=127.0.0.1` so `bmcond`'s unauthenticated `:9126` admin/flash API never binds to `0.0.0.0`.
- **Quadlet drop-ins:** copy [quadlet/drop-ins/openccu-radio-init-radioless.conf.example](../quadlet/drop-ins/openccu-radio-init-radioless.conf.example) and [quadlet/drop-ins/openccu-hmipserver-bmcond.conf.example](../quadlet/drop-ins/openccu-hmipserver-bmcond.conf.example) into `~/.config/containers/systemd/openccu-{radio-init,hmipserver}.container.d/`, set `BMCOND_ARGS`, and restart `openccu.service`.
- **Docker Compose:** layer [compose.bmcond.example.yml](../compose.bmcond.example.yml) on top of `docker-compose.yml`:
  ```sh
  BMCOND_ARGS="-E 192.0.2.50 --start-app" docker compose -f docker-compose.yml -f compose.bmcond.example.yml up -d
  ```


## Experimental multimacd UDS

For one dual-protocol radio, the patched image can serve BidCoS-RF and HmIP-RF
over two Unix sockets under the shared `/var/mmd`. Each client opens a
private raw PTY. This mode explicitly enables both protocols and supersedes
automatic radio selection. It does not support HM-LGW mode or HmIP-only firmware.

Install the four matching examples from [quadlet/drop-ins](../quadlet/drop-ins/)
under `~/.config/containers/systemd/openccu-<service>.container.d/uds.conf`
for `radio-init`, `multimacd`, `rfd` and `hmipserver`. Remove any direct
bmcond drop-in from hmipserver. Use the same UDS-capable image for all units.
For Docker Compose, layer [compose.uds.example.yml](../compose.uds.example.yml)
on top of `docker-compose.yml`:

```sh
BMCOND_ARGS="-E 192.0.2.50" \
  docker compose -f docker-compose.yml -f compose.uds.example.yml up -d
```

Configure the physical radio only on multimacd. The example uses GPIO.
For HB-RF-ETH replace the GPIO device mapping with host networking and
set `BMCOND_ARGS` to the Ethernet transport. Omit `--start-app` because
multimacd initializes the coprocessor. For a kernel-provided UART, omit
`BMCOND_ARGS` and map only `/dev/raw-uart`. Neither option needs `/dev/eq3loop`.

Reload the user manager and restart the stack after installing the drop-ins.
Radio initialization renders both interfaces and preserves configured LAN
gateways. Check `journalctl --user -u openccu-multimacd.service` if startup
stalls. Readiness requires the current daemon's initialization marker and both
sockets. To revert, remove all four UDS drop-ins and restore the original
hardware mappings before reloading and restarting.
