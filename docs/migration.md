# Migrating from OpenCCU / RaspberryMatic / CCU3

Covers migrating an existing OpenCCU, RaspberryMatic, or CCU3 (appliance, VM, or rootful container) to `rootless-stack/openccu-lite`.

> **Keep an unencrypted `.sbk` backup before starting.** It is your rollback path back to OpenCCU/CCU3 with all ReGaHSS programs, system variables, and WebUI settings intact.

---

## Before You Start

1. Create an **unencrypted `.sbk` backup** in OpenCCU/CCU3 (*Settings → Control panel → Security → Create backup*) and store it off the host.
2. Note your custom **BidCoS security key passphrase** (if set).
3. Take an offline snapshot of the old system (SD image, VM snapshot, or `/usr/local` tarball).
4. **Stop the old CCU completely before starting `openccu-lite`.** Running two centrals on the same radio network causes contention and diverges HmIP security counters.

---

## Path A: Recommended — `.sbk` Import via Web UI

1. Stop and disable the old OpenCCU / CCU3.
2. Deploy a fresh `openccu-lite` stack ([README.md](../README.md)), create the admin account, and accept the HMSL 2.0 license.
3. Go to **System → Backup → Restore or import a backup**, upload your `.sbk`, and choose **Import into this system** (preserves all devices, keys, radio identities, heating groups, LAN gateways, and names/rooms/functions from `homematic.regadom`).
4. Click **Import and reboot** (stages the import), then restart the stack so `openccu-radio-init` unpacks it:
   ```sh
   systemctl --user restart openccu.service   # Quadlets (as openccu-svc)
   docker compose down && docker compose up -d # Docker Compose
   ```
5. Verify interfaces and devices under **System → Status** and **System → Interfaces**.

---

## Path B: In-Place `/usr/local` Copy (Rootful OpenCCU Container)

1. Stop the old container and archive its data:
   ```sh
   sudo systemctl disable --now ccu.service
   sudo tar -C /opt/containers/openccu -czf /root/openccu-pre-lite-backup.tar.gz ccu_data
   ```
2. Copy data to `openccu-svc` and fix ownership:
   ```sh
   sudo rsync -a /opt/containers/openccu/ccu_data/ /srv/openccu-svc/data/
   sudo chown -R openccu-svc:openccu-svc /srv/openccu-svc/data
   ```
3. Ensure your chosen radio mode's host prerequisites are ready (driverless `bmcond` or `piVCCU` DKMS), then start `openccu.service`. On first start, `occulited` imports names/rooms/functions from `homematic.regadom` while keeping the file intact for the optional `openccu-logic` addon.

---

## What Changes

| Area | Behavior in `openccu-lite` |
| --- | --- |
| **Pairings, keys, heating groups, LAN gateways** | Preserved across BidCoS-RF, HmIP-RF, HmIP-Wired, BidCoS-Wired |
| **Device/channel names, rooms, functions** | Imported automatically from `homematic.regadom` into `meta.json` |
| **CCU programs & system variables** | Not executed natively; import into optional [openccu-logic](home-assistant.md#part-5--optional-logic-engine-openccu-logic) |
| **HM-Script, diagrams, favorites, ReGa addons** | Removed / disabled (CUxD, XML-API, mediola NEO) |
| **Classic XML-RPC (`2000`/`2001`/`2010`/`9292`)** | Off by default on fresh installs; configurable under **System → Remote access** |

---

## Changing Radio Hardware (HmIP Adapter Exchange)

- **BidCoS-RF** moves seamlessly to any BidCoS-capable radio using the imported address and keys.
- **HmIP-RF** automatically performs an **adapter exchange** when the module SGTIN changes (offline in local key mode; otherwise via eQ-3's key server). Check **System → Interfaces** for status (`hmip-exchanges.jsonl`). Battery-powered devices re-key on next wake-up.

---

## Reconnecting Integrations

### Home Assistant (`homematicip_local`)

Follow [docs/home-assistant.md](home-assistant.md) to deploy `openccu-loom` and switch `homematicip_local` to the **OpenCCU-Loom** backend.

> **Existing entry workaround:** If switching an existing config entry fails with `box_token is the only credential behind the box`, stop Home Assistant Core, back up `.storage/core.config_entries`, remove the stale `username` and `password` keys from the `homematicip_local` entry, and restart Home Assistant.

### Node-RED (`node-red-contrib-ccu`)

Use **≥ 4.10.1** (≥ 4.14.0 for `Logic` addon): open the CCU node, click **Pair with the system**, and approve on the **Status** page. (`ccu-script` and `ccu-poll` are no longer used.)

### ioBroker (`ioBroker.hm-rpc`)

Use **≥ 4.3.0** with the **openccu-lite** daemon type (paired over `lite-rpc`). Existing object IDs are preserved; remove `hm-rega` and `CUxD`.

---

## Rolling Back

1. Stop `openccu-lite` (`systemctl --user disable --now openccu.service` or `docker compose down`).
2. Restore your pre-migration snapshot / `ccu_data`, or restore your unencrypted `.sbk` in a fresh OpenCCU/CCU3.
3. **Encrypted `.sbk.age` backups:** download an unencrypted copy from OpenCCU-Lite, or decrypt locally:
   ```sh
   age -d -i key.txt -o backup.sbk backup.sbk.age
   ```
