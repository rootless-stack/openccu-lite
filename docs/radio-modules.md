# Radio Modules & Hardware Matrix

`openccu-radio-init` runs `occulited radio run` on every stack start, probing visible radio hardware and writing the active plan to `/run/occulite/radio/plan.json` (inspectable under **System → Interfaces → Connections**). Only the daemons required by your hardware and settings start; unused daemons stay stopped.

---

## Driverless Mode via `bmcond` (No Host DKMS — Experimental)

Bundles [tostmann/bmcond](https://github.com/tostmann/bmcond) (`busmatic-concentrator` `2026.12.4`) and a [Go PTY bridge](../src/uds-pty-bridge/) so you can run `openccu-lite` **without host DKMS kernel modules or `eq3_char_loop`** — ideal for Raspberry Pi 5, immutable Linux, NAS appliances (Synology/TrueNAS), and managed Docker hosts.

The daily [upstream-submodules workflow](../.github/workflows/upstream-submodules.yml) selects the latest stable numeric `bmcond` tag and updates the submodule and this page in the same PR. For a manual bump, check out the release tag in `vendor/bmcond`, update the version above and run `./tests/check-pins.sh`. The check compares the checked-out commit and documented version with the release in `vendor/bmcond/version.txt`.

> **Hardware-tested scope:** Dual-radio mode has been verified on real hardware with `HM-MOD-RPI-PCB` on Raspberry Pi GPIO (`/dev/ttyAMA0`) and `HB-RF-USB`. Other combinations (`HB-RF-USB-2`, `HB-RF-ETH`, `HmIP-RFUSB`, `RPI-RF-MOD`) are supported by `bmcond` and simulated in tests, and hardware reports are welcome.

### Supported Transports

| Hardware | `BMCOND_ARGS` (dual-radio) | `BMCOND_ARGS` (HmIP-only) | Device Passthrough |
| --- | --- | --- | --- |
| **`HB-RF-ETH`** (UDP) | `-E 192.0.2.50` | `-E 192.0.2.50 --start-app` | None (network only) |
| **`HB-RF-USB-2`** (`libusb`) | `-U 10c4:8c07` | `-U 10c4:8c07 --start-app` | `/dev/bus/usb` |
| **`HB-RF-USB`** (`libusb`) | `-U 0403:6f70` | `-U 0403:6f70 --start-app` | `/dev/bus/usb` |
| **`HmIP-RFUSB`** (`libusb`) | `-U 1b1f:c020` | `-U 1b1f:c020` | `/dev/bus/usb` |
| **Local UART** (e.g. Pi 5 GPIO) | `-t /dev/ttyAMA0` | `-t /dev/ttyAMA0 --start-app` | `/dev/ttyAMA0` |

- **USB passthrough:** Use `Volume=/dev/bus/usb:/dev/bus/usb` in Quadlets (or bind-mount `/dev/bus/usb` + `device_cgroup_rules: ["c 189:* rw"]` in Compose) instead of a single `--device` path so USB re-enumeration after a reset or replug recovers automatically. All USB VID/PIDs above are covered by `host/udev/60-openccu-lite-radio.rules`.
- **Firmware:** Modules must run `DualCoPro_App` firmware (the legacy `Co_CPU_App` firmware on `HM-MOD-RPI-PCB` does not work). Plain UART (`-t`) has no Raspberry Pi GPIO reset pin.

### Dual-Radio (`BidCoS-RF` + `HmIP-RF`)

Runs one dedicated `bmcond` backend container (`openccu-bmcond`) serving owner-only Unix stream sockets under `/var/bmcond` to separate `rfd` and `hmipserver` containers, each using its own private PTY under `/tmp/radio`. `multimacd` stays disabled, `occulited` runs with `RADIO_BACKEND=external`, and `bmcond`'s control API is disabled. Stop any previous owner of the radio module before switching; `HMLGW` responder mode is incompatible.

#### Docker Compose

Pass transport options only (do not add `--start-app`, `--raw-uart`, `--bidcos`, or `--hmip` — the backend manages them):

```sh
BMCOND_ARGS="-E 192.0.2.50" \
  docker compose -f docker-compose.yml -f compose.bmcond-dual.example.yml up -d
```

For private RPC networking, append `-f compose.lan.yml`. For local USB or UART, layer a small override on the `bmcond` service only:

```yaml
# Local UART (e.g. Pi 5 GPIO):
services:
  bmcond:
    devices: ["/dev/ttyAMA0:/dev/ttyAMA0"]

# USB adapter (HB-RF-USB / HB-RF-USB-2 / HmIP-RFUSB):
services:
  bmcond:
    volumes:
      - /dev/bus/usb:/dev/bus/usb
    device_cgroup_rules: ["c 189:* rw"]
```

#### Podman Quadlets

Install [quadlet/optional/openccu-bmcond.container](../quadlet/optional/openccu-bmcond.container) alongside the standard units, set `BMCOND_ARGS` (and `AddDevice=` or `Volume=/dev/bus/usb:/dev/bus/usb` if local), remove any HmIP-only drop-in, and install the three dual drop-ins under `~/.config/containers/systemd/`:

| Source in [quadlet/drop-ins/](../quadlet/drop-ins/) | Destination |
| --- | --- |
| `openccu-radio-init-dual.conf.example` | `openccu-radio-init.container.d/dual.conf` |
| `openccu-rfd-dual.conf.example` | `openccu-rfd.container.d/dual.conf` |
| `openccu-hmipserver-dual.conf.example` | `openccu-hmipserver.container.d/dual.conf` |

Run `systemctl --user daemon-reload && systemctl --user restart openccu.service`.

#### Readiness, Recovery & Rollback

- **Startup** — Both Compose and Quadlet start `bmcond` first. Its passive health check looks for at least one listening socket. Before starting either client, `radio-init` runs [bmcond-probe](../src/bmcond-probe/) against **both** sockets. It reads the module type, firmware, serial, SGTIN and both radio addresses, releases the sockets and passes a private `/tmp/radio/identity.json` to `occulited` via `RADIO_EXTERNAL_IDENTITY_FILE`.
- **Client connections** — Each client waits up to 30 s for its socket, then the [Go PTY bridge](../src/uds-pty-bridge/) allows up to 30 s to connect once the daemon opens the PTY.
- **Recovery:** If a backend disconnects, replaces its socket, blocks writes past bridge limits, or a daemon leaves its PTY disconnected for 120 s, the client supervisor exits non-zero so Compose/Quadlet restarts it. Verify both interfaces with a real command after a restart.
- **Rollback:** Stop the stack, remove the dual override/optional unit and its drop-ins, restore the previous radio config, and start the stack.

#### Startup without a radio

Dual mode gives the probe eight seconds to read a complete identity. If the radio is missing, unresponsive or returns invalid data, the Web UI starts and the radio plan uses the external label **Radio unavailable - retrying**. Both client containers wait without launching `rfd` or `HMIPServer`. Their health checks accept this intentional wait, so check the interfaces in the UI for actual radio availability. The planner records the reason in `/run/occulite/radio/bmcond.pending` and logs the probe error.

After each failed attempt the planner waits ten seconds and probes again. When a known module returns, it regenerates the plan and releases both clients without restarting the Web UI. Factory resets and restores run only once at startup. Configuration or storage errors that prevent writing a plan still fail startup.

A missing host device mapped with `devices:` can stop Docker from creating the backend container. Fix the mapping or reconnect the hardware and start the backend again. The planner needs both ports for dual mode.

#### Replacing a radio

Stop the whole stack before changing hardware. A running stack probes only during startup and recovery from a failed startup. Restarting just `bmcond` keeps the previous plan.

If the detected SGTIN differs from the saved HmIP module or is absent from an existing set of HMIPServer identity files, the plan label changes to **Radio replacement awaiting confirmation**. The saved pin and pairing files remain in place. Check the SGTIN in the `radio-init` logs against the new device and back up the system before allowing HMIPServer to attempt an adapter exchange.

For an intentional exchange, set `BMCOND_ACCEPT_SGTIN` to the exact 24-digit hexadecimal SGTIN **only on radio-init**. Use the service's `environment` in a Compose override or `Environment=BMCOND_ACCEPT_SGTIN=...` in the Quadlet planner's `[Container]` drop-in. Restart the full stack (including daemon-reload for Quadlet). Verify HmIP communication before removing the override. Approval allows an exchange attempt and cannot guarantee that HMIPServer will migrate the network.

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
