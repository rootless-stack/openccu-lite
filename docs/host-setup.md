# Host Setup, Firewall & Image Verification

Platform-specific prerequisites, host firewall rules, and Sigstore/Rekor verification referenced from [README.md](../README.md).

---

## Host Firewall Configuration

Because every container runs with `DropCapability=ALL` (no `CAP_NET_ADMIN`), **`openccu-lite`'s Firewall page cannot edit host firewall rules**. Manage rules directly in `ufw`, `nftables`, or `firewalld`.

All core internal daemons (`occulited` `8183`/`8184`, `hs485d` `32000`, `rfd` `32001`, `hmipserver` `32010`/`39292`, and optional `openccu-logic` `8301`/`31310`) bind strictly to **`127.0.0.1`** and need no inbound rules.

### Inbound Ports (LAN → Host)

Restrict to your LAN subnet (e.g. `192.168.1.0/24`) and open only what you deploy:

| Port / Proto | Component | When Needed |
| --- | --- | --- |
| `8080/tcp`, `443/tcp` | `openccu-caddy` (or external proxy) | Web UI / `lite-rpc` access |
| `8119/tcp` | `openccu-loom` | Home Assistant (`homematicip_local` Loom backend) + Config UI |
| `5353/udp` | `openccu-loom` | Optional LAN mDNS auto-discovery |
| `5540/udp` | `openccu-loom` | Optional Matter bridge (off by default) |
| `2000/tcp`, `2001/tcp` | `openccu-hmlangw` | Only in BidCoS LAN-gateway mode (`data/HMLGW`) |
| `2000`, `2001`, `2010`, `9292/tcp` | Classic XML-RPC | Off by default — only if enabled under **System → Remote access** |

> **No callback ports for `openccu-loom`:** `openccu-loom` uses loopback `lite-rpc` (`127.0.0.1:8183`), so ports `8120` and `8129` do not need to be opened.

### Outbound Ports (Host → LAN Radio Gateways)

If outbound traffic is filtered, allow LAN egress to your network-attached gateways:

| Port / Proto | Gateway | Purpose |
| --- | --- | --- |
| `43438/tcp`, `43439/tcp`, `43439/udp` | `HmIP-HAP`, `HmIPW-DRAP` | HmIP / HmIP-Wired discovery & control |
| `2000/tcp`, `2001/tcp` | `HM-LGW`, `HMW-LGW` | Classic BidCoS LAN gateways |
| `3008/tcp`, `3008/udp` | `HB-RF-ETH` | Remote raw-UART bridge (`hb_rf_eth` / `bmcond`) |

### Examples (`ufw` / `nftables`)

```sh
# ufw
LAN=192.168.1.0/24
sudo ufw allow from "$LAN" to any port 8080,443 proto tcp comment "openccu-caddy"
sudo ufw allow from "$LAN" to any port 8119 proto tcp comment "openccu-loom"
sudo ufw allow from "$LAN" to any port 5353 proto udp comment "openccu-loom mDNS"
```

```nft
# nftables (inside your input chain)
ip saddr 192.168.1.0/24 tcp dport { 8080, 443, 8119 } accept comment "openccu"
```

---

## Raspberry Pi GPIO Header (`RPI-RF-MOD` / `HM-MOD-RPI-PCB`)

For **Standard (`piVCCU`)** mode on a Pi GPIO header, install the Device Tree package alongside `pivccu-modules-dkms`:

```sh
sudo apt-get install -y pivccu-modules-raspberrypi
```

For both **Driverless (`bmcond -t /dev/ttyAMA0`)** and **Standard** modes, enable the hardware UART and free it from Bluetooth/console:

1. `/boot/firmware/config.txt` (or `/boot/config.txt`): add `enable_uart=1` and (on Pi 3/4) `dtoverlay=miniuart-bt` or `dtoverlay=disable-bt`.
2. `/boot/firmware/cmdline.txt`: remove `console=serial0,115200` / `console=ttyAMA0,115200`.
3. Reboot and verify `/dev/raw-uart` (or `/dev/ttyAMA0` in driverless mode) exists.

---

## UEFI Secure Boot (`x86_64`, Standard Mode Only)

Unsigned DKMS modules fail with `Key was rejected by service` under Secure Boot. Enroll your distribution's DKMS MOK once and confirm on reboot:

```sh
sudo mokutil --import /var/lib/dkms/mok.pub
sudo reboot
```

---

## Non-APT Linux Distributions (Standard Mode Only)

Build the kernel modules directly from `openccu-lite`'s pinned `piVCCU` tag (requires `git`, `make`, `gcc`, and kernel headers):

```sh
git clone --depth 1 --branch v3.0.3 \
  https://git.openccu-lite.de/openccu-lite/piVCCU.git /usr/src/pivccu-lite
make -C /usr/src/pivccu-lite/kernel all
sudo make -C /usr/src/pivccu-lite/kernel install
sudo depmod -a && sudo modprobe eq3_char_loop
```

Re-run after host kernel upgrades (or register `/usr/src/pivccu-lite/kernel` with `dkms`).

---

## Enforcing Sigstore and Rekor Image Signatures

Every image under `ghcr.io/rootless-stack/openccu-lite` is signed with both GitHub Actions keyless OIDC and the organization key ([cosign.pub](https://github.com/rootless-stack/base/blob/main/sigstore/cosign.pub)) and logged in [Rekor](https://docs.sigstore.dev/logging/overview/).

### Automatic verification in Podman

```sh
# 1. As root: install signing and Rekor public keys
sudo install -d -m 0755 /opt/rootless-stack/base/sigstore
sudo curl -fsSL https://raw.githubusercontent.com/rootless-stack/base/main/sigstore/cosign.pub \
  -o /opt/rootless-stack/base/sigstore/cosign.pub
sudo curl -fsSL https://raw.githubusercontent.com/rootless-stack/base/main/sigstore/rekor.pub \
  -o /opt/rootless-stack/base/sigstore/rekor.pub

# 2. As openccu-svc: enforce signatures for ghcr.io/rootless-stack/*
sudo -u openccu-svc mkdir -p /srv/openccu-svc/.config/containers/registries.d
sudo -u openccu-svc curl -fsSL \
  https://raw.githubusercontent.com/rootless-stack/base/main/containers/policy.json \
  -o /srv/openccu-svc/.config/containers/policy.json
sudo -u openccu-svc curl -fsSL \
  https://raw.githubusercontent.com/rootless-stack/base/main/containers/registries.d/rootless-stack.yaml \
  -o /srv/openccu-svc/.config/containers/registries.d/rootless-stack.yaml
```

### Manual verification with `cosign`

```sh
cosign verify ghcr.io/rootless-stack/openccu-lite:3 \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity https://github.com/rootless-stack/.github/.github/workflows/promote-image.yml@refs/heads/main \
  --certificate-github-workflow-repository rootless-stack/openccu-lite
```
