# Migrating from OpenCCU / RaspberryMatic / CCU3 to `rootless-stack/openccu-lite`

This guide covers migrating an existing **OpenCCU**, **RaspberryMatic**, or **eQ-3 CCU3** installation (appliance, VM, or rootful `ghcr.io/openccu/openccu` container) to `rootless-stack/openccu-lite`.

> **Take a backup (`.sbk`) before you start and keep it.** It is your rollback path back to OpenCCU/CCU3 with all ReGaHSS programs, system variables, and WebUI settings intact.

---

## Pre-Migration Checklist

1. **Create an unencrypted `.sbk` backup** in OpenCCU/CCU3 (*Settings → Control panel → Security → Create backup*) and store it off the host.
2. **Verify your BidCoS security key passphrase** (if you set a custom security key on BidCoS-RF). OpenCCU-Lite preserves the existing key seamlessly, but you will need the passphrase if you ever move BidCoS devices to another key later.
3. **Take a full offline snapshot** of the old system (SD card image, VM snapshot, or tarball of your rootful container's `/usr/local` data volume).
4. **Stop the old OpenCCU / CCU3 completely before starting OpenCCU-Lite.** Never run two central units against the same radio network simultaneously — doing so causes radio contention and diverges HmIP security counters.

---

## Path A: Recommended — `.sbk` Backup Import via Web UI

Use this path when moving from any OpenCCU / RaspberryMatic / CCU3 appliance, VM, or container into a fresh `rootless-stack/openccu-lite` instance.

1. **Stop and disable the old OpenCCU / CCU3** (and detach/free the radio hardware if moving on the same host).
2. **Start a fresh `openccu-lite` stack** following [README.md](../README.md) (`systemctl --user start openccu.service` or `docker compose up -d`).
3. **Complete initial setup** in the OpenCCU-Lite Web UI:
   - Create an administrator account.
   - Review and accept the **HMSL 2.0** license prompt.
4. **Import the OpenCCU `.sbk` backup:**
   - Go to **System → Backup → Restore or import a backup** and upload your `.sbk` file.
   - `occulited` inspects the archive and offers **Import into this system** (OpenCCU backups are imported, never blindly overwritten over openccu-lite system config).
   - Always imported: all paired devices across BidCoS-RF, HmIP-RF, HmIP-Wired, and BidCoS-Wired, cryptographic keys, radio identities, heating groups, LAN gateways, and device/channel names, rooms, and functions from `homematic.regadom`.
   - Select optional checkboxes as needed (HB-RF-ETH address, syslog, or Classic XML-RPC if external clients still rely on ports `2000`/`2001`/`2010`/`9292`).
   - Click **Import and reboot** — in the container, this stages `/usr/local/.doBackupRestore` and `/usr/local/tmp/usr_local.tar.gz`.
5. **Restart the stack** so `openccu-radio-init` unpacks the staged import and regenerates the radio plan:
   ```sh
   # Quadlets (as openccu-svc):
   systemctl --user restart openccu.service

   # Docker Compose:
   docker compose down && docker compose up -d
   ```
6. **Verify devices and interfaces** under **System → Status** and **System → Interfaces**.

---

## Path B: In-Place `/usr/local` Migration (Rootful `ghcr.io/openccu/openccu` Container)

Use this path when replacing a rootful OpenCCU container on the same host and preserving the existing `/usr/local` data volume directly.

1. **Stop and disable the rootful OpenCCU container:**
   ```sh
   sudo systemctl disable --now ccu.service
   ```
2. **Archive the existing `ccu_data` directory** as rollback insurance:
   ```sh
   sudo tar -C /opt/containers/openccu -czf /root/openccu-pre-lite-backup.tar.gz ccu_data
   ```
3. **Copy `/usr/local` data into `openccu-svc`'s data directory and fix ownership:**
   Rootful OpenCCU writes files owned by `root:root`; rootless `openccu-svc` must own them so `rfd`, `hmipserver`, `hs485d`, and `occulited` can update state without root privileges:
   ```sh
   sudo rsync -a /opt/containers/openccu/ccu_data/ /srv/openccu-svc/data/
   sudo chown -R openccu-svc:openccu-svc /srv/openccu-svc/data
   ```
4. **Ensure host kernel modules & udev rules are active** (`eq3_char_loop` loaded, `60-openccu-lite-radio.rules` applied, `90-openccu-svc.conf` RT limit active).
5. **Start `openccu-lite`:**
   ```sh
   # Quadlets (as openccu-svc):
   systemctl --user enable --now openccu.service
   ```
   On first start, `occulited` automatically imports device/channel names, rooms, and functions from `homematic.regadom`, cleans up obsolete WebUI/diagram/NEO remnants, and keeps `homematic.regadom` intact so the optional **Logic** addon can import CCU programs and system variables later.

---

## What Changes After Switching

| Area | Behavior in `openccu-lite` |
| --- | --- |
| **Pairings, keys, heating groups, LAN gateways** | Preserved across BidCoS-RF, HmIP-RF, HmIP-Wired, and BidCoS-Wired |
| **Device/channel names, rooms, functions** | Imported automatically from `homematic.regadom` into `meta.json` |
| **CCU programs & system variables** | Not executed natively (no `ReGaHss`). `homematic.regadom` is kept so the [Logic](https://git.openccu-lite.de/openccu-lite/lite-addon-logic) addon can import them |
| **HM-Script, WebUI diagrams, favorites** | Removed (move script logic to Home Assistant, Node-RED, or ioBroker) |
| **ReGa-dependent addons (CUxD, XML-API, mediola NEO)** | Incompatible and disabled automatically |
| **Classic XML-RPC (`2000`, `2001`, `2010`, `9292`)** | Off by default on fresh installs; toggle or configure auth under **System → Remote access** |

---

## Changing Radio Hardware (HmIP Adapter Exchange)

- **BidCoS-RF** moves seamlessly to any new BidCoS-capable radio module using the imported address and keys.
- **HmIP-RF** is cryptographically bound to the radio module's SGTIN. When starting with a different HmIP module, `hmipserver` automatically performs an **adapter exchange**:
  - In **local key mode**, the exchange completes offline.
  - Otherwise, `hmipserver` contacts eQ-3's key server over the internet. Check **System → Interfaces** for exchange status (`pending`, `done`, or `rejected`; history is logged in `/usr/local/etc/config/occulite/hmip-exchanges.jsonl`).
  - Battery-powered HmIP devices re-key the next time they wake up (press their config button or allow several hours).

---

## Reconnecting External Smart-Home Integrations

### Home Assistant (`homematicip_local`)

`homematicip_local`'s direct CCU backend relies on ReGaHSS JSON-RPC, which `openccu-lite` does not provide. Connect through **[OpenCCU-Loom](https://github.com/SukramJ/openccu-loom)** using the bundled optional Quadlet (`quadlet/optional/openccu-loom.container`) — see **[docs/home-assistant.md](home-assistant.md)** for the full step-by-step walkthrough:

1. Deploy `openccu-loom` and pair it with `occulited` (on `127.0.0.1:8183`).
2. In Home Assistant, switch `homematicip_local` to the **OpenCCU-Loom** backend pointing at `<openccu-host>:8119`.
3. **Existing entry workaround:** Some `homematicip_local` versions retain legacy `username`/`password` keys when switching an existing config entry and abort with `box_token is the only credential behind the box`. Stop Home Assistant Core, back up `.storage/core.config_entries`, remove the stale `username` and `password` keys from the `homematicip_local` entry, and restart Home Assistant.

### Node-RED (`node-red-contrib-ccu`)

Use **`node-red-contrib-ccu` ≥ 4.10.1** (≥ 4.14.0 for `Logic` addon sysvars/programs):

1. Open the CCU connection node and click **Pair with the system** (approving the pairing code on the OpenCCU-Lite **Status** page), which grants `rpc:read` / `rpc:operate` over `lite-rpc` without needing Classic XML-RPC callbacks.
2. `ccu-script` and `ccu-poll` are no longer applicable without `ReGaHss`.

### ioBroker (`ioBroker.hm-rpc`)

Use **`ioBroker.hm-rpc` ≥ 4.3.0** with the **openccu-lite** daemon type (paired over `lite-rpc` on the web port). Existing object IDs are preserved; remove `hm-rega` and `CUxD` instances.

---

## Rolling Back to OpenCCU / CCU3

1. Stop `openccu-lite` (`systemctl --user disable --now openccu.service` or `docker compose down`).
2. Restore your pre-migration offline snapshot (or re-enable rootful `ccu.service` with the archived `ccu_data` directory), **or** install OpenCCU fresh and restore the pre-migration `.sbk` backup in OpenCCU's WebUI.
3. **Encrypted `.sbk.age` backups:** OpenCCU cannot read `.sbk.age` files directly. Either download an unencrypted copy in OpenCCU-Lite (*Download unencrypted (for OpenCCU or a CCU3)*) or decrypt locally with your recovery kit:
   ```sh
   age -d -i key.txt -o backup.sbk backup.sbk.age
   ```
