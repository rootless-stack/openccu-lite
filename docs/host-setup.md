# Platform-Specific Host Setup & Image Verification

This guide covers platform-specific kernel prerequisites, host firewall rules, and cryptographic image verification options referenced from the main [README](../README.md).

---

## Host Firewall Configuration

Because every container in this stack runs unprivileged with `DropCapability=ALL` (no `CAP_NET_ADMIN`), **`openccu-lite`'s built-in Firewall page cannot modify host `iptables`/`nftables` rules**. Manage inbound and outbound rules directly in your host firewall (`ufw`, `nftables`, or `firewalld`).

All core internal daemons (`occulited` `8183`/`8184`, `hs485d` `32000`, `rfd` `32001`, `hmipserver` `32010`/`39292`, and optional `openccu-logic` `8301`/`31310`) bind strictly to **`127.0.0.1`** and never need inbound firewall rules.

### Inbound Ports (LAN → Host)

Open only the ports for the optional components you actually deploy, restricted to your LAN subnet (e.g. `192.168.1.0/24`):

| Port / Proto | Component | When Needed |
| --- | --- | --- |
| `80/tcp` | `openccu-caddy` (or external proxy) | Plain HTTP Web UI / `lite-rpc` access |
| `443/tcp` | `openccu-caddy` (or external proxy) | HTTPS Web UI / `lite-rpc` access |
| `8119/tcp` | `openccu-loom` | Config UI + REST/WebSocket for Home Assistant (`homematicip_local` Loom backend) |
| `5353/udp` | `openccu-loom` | Optional mDNS auto-discovery on the LAN |
| `5540/udp` | `openccu-loom` | Optional Matter bridge (off by default) |
| `2000/tcp`, `2001/tcp` | `openccu-hmlangw` | Only when running this host as a BidCoS LAN gateway (`data/HMLGW`) |
| `2000`, `2001`, `2010`, `9292/tcp` | Classic XML-RPC | Off by default — only if explicitly enabled under **System → Remote access** for legacy clients |

> **No callback ports for `openccu-loom`:** When `openccu-loom` talks to `openccu-lite` on `127.0.0.1:8183`, it uses `lite-rpc` over loopback — ports `8120` and `8129` do **not** need to be opened on the host firewall.

### Outbound Ports (Host → LAN Radio Gateways)

If your host firewall restricts outbound traffic, allow outbound LAN connections to any network-attached Homematic gateways you use:

| Port / Proto | Gateway | Purpose |
| --- | --- | --- |
| `43438/tcp`, `43439/tcp`, `43439/udp` | `HmIP-HAP`, `HmIPW-DRAP` | HmIP / HmIP-Wired access point discovery & control |
| `2000/tcp`, `2001/tcp` | `HM-LGW`, `HMW-LGW` | Classic BidCoS-RF / BidCoS-Wired LAN gateways |
| `3008/tcp`, `3008/udp` | `HB-RF-ETH` | Remote raw-UART radio bridge (`hb_rf_eth` / `bmcond`) |

### Example: `ufw` (Debian / Ubuntu / Raspberry Pi OS)

```sh
LAN=192.168.1.0/24

# Optional Caddy reverse proxy (Web UI + /addons/logic/ + lite-rpc)
sudo ufw allow from "$LAN" to any port 80 proto tcp comment "openccu-caddy HTTP"
sudo ufw allow from "$LAN" to any port 443 proto tcp comment "openccu-caddy HTTPS"

# Optional OpenCCU-Loom (Home Assistant + Config UI)
sudo ufw allow from "$LAN" to any port 8119 proto tcp comment "openccu-loom API/UI"
# Optional mDNS discovery:
sudo ufw allow from "$LAN" to any port 5353 proto udp comment "openccu-loom mDNS"
```

### Example: `nftables`

```nft
# Inside your input chain (assuming established,related and iif lo are accepted):
ip saddr 192.168.1.0/24 tcp dport { 80, 443 } accept comment "openccu-caddy"
ip saddr 192.168.1.0/24 tcp dport 8119 accept comment "openccu-loom"
```

---

## Raspberry Pi GPIO Header (`RPI-RF-MOD` / `HM-MOD-RPI-PCB`)

When mounting a radio module directly on the 40-pin Raspberry Pi GPIO header (rather than via USB or `HB-RF-ETH`), install the Device Tree overlay package in addition to `pivccu-modules-dkms`:

```sh
sudo apt-get install -y pivccu-modules-raspberrypi
```

Then ensure the hardware UART is enabled and not claimed by Bluetooth or the Linux serial console:

1. **`/boot/firmware/config.txt`** (`/boot/config.txt` on older releases):
   - Ensure `enable_uart=1` is present.
   - On Raspberry Pi 3 / 4, free the primary PL011 UART from Bluetooth with `dtoverlay=miniuart-bt` (or `dtoverlay=disable-bt` if Bluetooth is unused).
2. **`/boot/firmware/cmdline.txt`**:
   - Remove `console=serial0,115200` (or `console=ttyAMA0,115200`) if present so the kernel does not output serial console text to the radio module.
3. **Reboot** the Raspberry Pi and verify `/dev/raw-uart` exists:
   ```sh
   ls -l /dev/raw-uart /dev/eq3loop
   ```

---

## UEFI Secure Boot (`x86_64` Hosts)

On `x86_64` hosts with UEFI Secure Boot enabled, unsigned DKMS modules (`generic_raw_uart.ko`, `eq3_char_loop.ko`, `hb_rf_usb_2.ko`, `hb_rf_eth.ko`) will be rejected by the kernel with `Key was rejected by service`.

Enroll your distribution's auto-generated DKMS Machine Owner Key (MOK) once and confirm enrollment in the blue MOK Manager screen on the next reboot:

```sh
sudo mokutil --import /var/lib/dkms/mok.pub
sudo reboot
```

---

## Non-APT Linux Distributions (Fedora, Arch, openSUSE)

On distributions without the `apt.pivccu.de` repository, build and install the kernel drivers directly from `openccu-lite`'s pinned `piVCCU` tree (install `git`, `make`, `gcc`, and your running kernel's `kernel-devel` / `linux-headers` package first):

```sh
git clone --depth 1 --branch v3.0.2 \
  https://git.openccu-lite.de/openccu-lite/piVCCU.git /usr/src/pivccu-lite
make -C /usr/src/pivccu-lite/kernel all
sudo make -C /usr/src/pivccu-lite/kernel install
sudo depmod -a
sudo modprobe eq3_char_loop
```

Re-run `make all && sudo make install` after host kernel upgrades (or register `/usr/src/pivccu-lite/kernel` with `dkms`).

---

## Enforcing Sigstore and Rekor Image Signatures

Every image published under `ghcr.io/rootless-stack/openccu-lite` is signed twice and logged in the public [Rekor](https://docs.sigstore.dev/logging/overview/) transparency log:

1. **Keyless OIDC signature** tied to the publishing GitHub Actions workflow.
2. **Organization key signature** ([cosign.pub](https://github.com/rootless-stack/base/blob/main/sigstore/cosign.pub)), which Podman verifies natively without `cosign` installed.

### Automatic verification in Podman

Install the public keys and trust policy from [rootless-stack/base](https://github.com/rootless-stack/base#signed-images-and-automatic-updates):

```sh
# 1. As root: place the signing and Rekor public keys
sudo install -d -m 0755 /opt/rootless-stack/base/sigstore
sudo curl -fsSL https://raw.githubusercontent.com/rootless-stack/base/main/sigstore/cosign.pub \
  -o /opt/rootless-stack/base/sigstore/cosign.pub
sudo curl -fsSL https://raw.githubusercontent.com/rootless-stack/base/main/sigstore/rekor.pub \
  -o /opt/rootless-stack/base/sigstore/rekor.pub

# 2. As openccu-svc: enable signature enforcement for ghcr.io/rootless-stack/*
sudo -u openccu-svc mkdir -p /srv/openccu-svc/.config/containers/registries.d
sudo -u openccu-svc curl -fsSL \
  https://raw.githubusercontent.com/rootless-stack/base/main/containers/policy.json \
  -o /srv/openccu-svc/.config/containers/policy.json
sudo -u openccu-svc curl -fsSL \
  https://raw.githubusercontent.com/rootless-stack/base/main/containers/registries.d/rootless-stack.yaml \
  -o /srv/openccu-svc/.config/containers/registries.d/rootless-stack.yaml
```

With this policy in place, Podman and `podman-auto-update.timer` reject any image from `ghcr.io/rootless-stack/` lacking a valid signature and Rekor transparency log entry.

### Manual verification with `cosign`

```sh
cosign verify ghcr.io/rootless-stack/openccu-lite:3 \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity https://github.com/rootless-stack/.github/.github/workflows/promote-image.yml@refs/heads/main \
  --certificate-github-workflow-repository rootless-stack/openccu-lite
```
