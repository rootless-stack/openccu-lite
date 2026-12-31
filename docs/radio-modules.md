# Radio Modules & Hardware Matrix

`openccu-radio-init` runs `occulited radio run` on every stack start, probing visible radio hardware and writing the active plan to `/run/occulite/radio/plan.json` (inspectable under **System → Interfaces → Connections**). Only the daemons required by your hardware and settings start; unused daemons stay stopped.

---

## Driverless Mode via `bmcond` (No Host DKMS — Experimental)

Bundles [tostmann/bmcond](https://github.com/tostmann/bmcond) (`busmatic-concentrator` `2026.12.4`) so you can run `openccu-lite` **without host DKMS kernel modules or `eq3_char_loop`** — ideal for Raspberry Pi 5, immutable Linux, NAS appliances (Synology/TrueNAS), and managed Docker hosts.

The daily [upstream-submodules workflow](../.github/workflows/upstream-submodules.yml) selects the latest stable numeric `bmcond` tag and updates the submodule and this page in the same PR. For a manual bump, check out the release tag in `vendor/bmcond`, update the version above and run `./tests/check-pins.sh`. The check compares the checked-out commit and documented version with the release in `vendor/bmcond/version.txt`.

### Supported Transports

| Hardware | `BMCOND_ARGS` (HmIP-only) | Device Passthrough |
| --- | --- | --- |
| **`HB-RF-ETH`** (UDP) | `-E 192.0.2.50 --start-app` | None (network only) |
| **`HB-RF-USB-2`** (`libusb`) | `-U 10c4:8c07 --start-app` | `/dev/bus/usb` |
| **`HB-RF-USB`** (`libusb`) | `-U 0403:6f70 --start-app` | `/dev/bus/usb` |
| **`HmIP-RFUSB`** (`libusb`) | `-U 1b1f:c020` | `/dev/bus/usb` |
| **Local UART** (e.g. Pi 5 GPIO) | `-t /dev/ttyAMA0 --start-app` | `/dev/ttyAMA0` |

- **USB passthrough:** Use `Volume=/dev/bus/usb:/dev/bus/usb` in Quadlets (or bind-mount `/dev/bus/usb` + `device_cgroup_rules: ["c 189:* rw"]` in Compose) instead of a single `--device` path so USB re-enumeration after a reset or replug recovers automatically. All USB VID/PIDs above are covered by `host/udev/60-openccu-lite-radio.rules`.

### HmIP-Only (`HmIP-RF` + `VirtualDevices`)

Runs `bmcond` in-container inside `openccu-hmipserver` so `HMIPServer` opens the PTY directly without a separate backend container. `run-hmipserver.sh` forces `BMCOND_API_BIND=127.0.0.1` so `bmcond`'s unauthenticated `:9126` API never binds to `0.0.0.0`.

- **Docker Compose:**
  ```sh
  BMCOND_ARGS="-E 192.0.2.50 --start-app" \
    docker compose -f docker-compose.yml -f compose.bmcond.example.yml up -d
  ```
- **Podman Quadlets:** Install under `~/.config/containers/systemd/`, set `BMCOND_ARGS` in `bmcond.conf`, then `systemctl --user daemon-reload && systemctl --user restart openccu.service`:

  | Source in [quadlet/drop-ins/](../quadlet/drop-ins/) | Destination |
  | --- | --- |
  | `openccu-radio-init-radioless.conf.example` | `openccu-radio-init.container.d/radioless.conf` |
  | `openccu-radio-init-radioless.conf.example` | `openccu-rfd.container.d/radioless.conf` |
  | `openccu-hmipserver-bmcond.conf.example` | `openccu-hmipserver.container.d/bmcond.conf` |

---

## Standard Hardware Matrix (`piVCCU` Kernel Drivers & LAN Gateways)

| Hardware | Protocols | Host Driver | Device Node | Daemons Started |
| --- | --- | --- | --- | --- |
| **RPI-RF-MOD** (Pi GPIO) | BidCoS-RF + HmIP-RF | `pivccu-modules-raspberrypi` + `pivccu-modules-dkms` | `/dev/raw-uart` | `multimacd`, `rfd`, `hmipserver` |
| **HM-MOD-RPI-PCB** (Pi GPIO) | BidCoS-RF + HmIP-RF | `pivccu-modules-raspberrypi` + `pivccu-modules-dkms` | `/dev/raw-uart` | `multimacd`, `rfd`, `hmipserver` |
| **HB-RF-USB** / **HB-RF-USB-2** | BidCoS-RF + HmIP-RF | `pivccu-modules-dkms` | `/dev/raw-uart*` | `multimacd`, `rfd`, `hmipserver` |
| **HmIP-RFUSB** (firmware `4.x`) | BidCoS-RF + HmIP-RF | `pivccu-modules-dkms` | `/dev/raw-uart*` | `multimacd`, `rfd`, `hmipserver` |
| **HmIP-RFUSB-TK** / `< 4.0` | HmIP-RF only | `pivccu-modules-dkms` or `cp210x` | `/dev/raw-uart*` | `hmipserver` directly |
| **HM-CFG-USB-2** (`1b1f:c00f`) | BidCoS-RF only | None (`libusb` via udev) | `/dev/bus/usb/*` | `rfd` (+ `HMServer.jar`) |
| **HB-RF-ETH** | BidCoS-RF + HmIP-RF | `pivccu-modules-dkms` (`hb_rf_eth`) | `/dev/raw-uart*` | `multimacd`, `rfd`, `hmipserver` |
| **HM-LGW** / **HM-CFG-LAN** | BidCoS-RF (LAN) | None (`Network=host`) | none | `rfd` |
| **HMW-LGW** | BidCoS-Wired (LAN) | None (`Network=host`) | none | `hs485d` |
| **HmIP-HAP** / **HmIPW-DRAP** | HmIP-RF / Wired (LAN) | None (requires local HmIP module) | via HmIP module | `hmipserver` |
| **None** (`HmIP=none`, `BidCoS=none`) | VirtualDevices only | None | none | `hmipserver` (`HMServer.jar`), `occulited` |

---

## Hardware-Specific Configuration (`piVCCU` & LAN)

### Multiple Radio Modules

Expose additional `/dev/raw-uart1` nodes to `radio-init`, `multimacd`, and `hmipserver`, then assign protocols under **System → Interfaces → Connections** and restart:

- **Quadlet drop-ins** (`openccu-{radio-init,multimacd,hmipserver}.container.d/devices.conf`):
  ```ini
  [Container]
  AddDevice=/dev/raw-uart1:/dev/raw-uart1
  ```
- **Compose** (`compose.override.yml`): add `/dev/raw-uart1:/dev/raw-uart1` under `devices:` for `radio-init`, `multimacd`, and `hmipserver`.

### Direct HmIP-Only Module (`HmIP-RFUSB-TK` or `HmIP=direct`, `BidCoS=none`)

When `multimacd` is skipped, override `AddDevice=` on `openccu-hmipserver` (`openccu-hmipserver.container.d/devices.conf`) so it opens `/dev/raw-uart` directly:

```ini
[Container]
AddDevice=
AddDevice=/dev/raw-uart:/dev/raw-uart
```

### `HM-CFG-USB-2` (`1b1f:c00f`)

Expose `/dev/bus/usb` to `openccu-radio-init` and `openccu-rfd` via `Volume=/dev/bus/usb:/dev/bus/usb` (clear `AddDevice=` on `openccu-rfd` if there is no `/dev/mmd_bidcos`).

### `HB-RF-ETH` (Kernel Driver)

Rootless containers cannot `modprobe` or write `/sys/class/hb-rf-eth/hb-rf-eth/connect`; configure the host kernel module directly:

```sh
sudo cp /opt/rootless-stack/openccu-lite/host/modprobe.d/hb_rf_eth.conf.example /etc/modprobe.d/hb_rf_eth.conf
# Edit /etc/modprobe.d/hb_rf_eth.conf and set connect=<HB-RF-ETH-IP>
sudo sed -i 's/^# hb_rf_eth$/hb_rf_eth/' /etc/modules-load.d/openccu-lite.conf
sudo modprobe hb_rf_eth
```

### LAN-Gateway-Only or Radioless Setup

1. Clear `AddDevice=` on `openccu-radio-init`, `openccu-rfd`, and `openccu-hmipserver` (or remove `devices:` in Compose).
2. For `VirtualDevices` alone, set `occulite.hmip.adapter=none` in `data/etc/config/crRFD/hmip_user.conf` (or via **System → Interfaces → Connections**).
3. Add `HM-LGW` / `HMW-LGW` under **System → Interfaces → LAN devices** and restart the stack.

### BidCoS LAN-Gateway Mode (`/usr/local/HMLGW`)

Create an empty `data/HMLGW` marker file and restart (with `--profile langw` in Compose). `openccu-radio-init` enables `multimacd` and `hmlangw` only.
