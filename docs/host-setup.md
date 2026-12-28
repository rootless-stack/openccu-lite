# Platform-Specific Host Setup & Image Verification

This guide covers platform-specific kernel prerequisites and cryptographic image verification options referenced from the main [README](../README.md).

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
