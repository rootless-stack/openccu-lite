# Optional Caddy Reverse Proxy, OpenCCU-Loom & Home Assistant Setup

This guide walks through adding the two optional companion Quadlets — **Caddy** (for LAN web access to `occulited` on port `:80` and optionally self-signed `:443`) and **OpenCCU-Loom** (the bridge daemon) — and connecting the stack to **Home Assistant** using the **Homematic(IP) Local for OpenCCU** (`homematicip_local`) integration.

```text
Browser (LAN) ──► Caddy (:80 / optional self-signed :443) ──► occulited (127.0.0.1:8183)
                                                                      ▲
                                                              loopback lite-rpc
                                                                      │
Home Assistant (homematicip_local, Loom backend) ──► OpenCCU-Loom (:8119)
```

Both companion units run rootless as `openccu-svc`, with `ReadOnly=true`, `NoNewPrivileges=true`, and the shared `rootless-stack` seccomp profile, and are managed alongside the core stack by `systemctl --user start|stop|restart openccu.service`.

---

## Part 1 — Optional Caddy Reverse Proxy (`openccu-caddy`)

`occulited` binds strictly to `127.0.0.1:8183`. If you do not already run a reverse proxy on the host, deploy `quadlet/optional/openccu-caddy.container` to expose the OpenCCU-Lite Web UI on port `:80` (and optionally self-signed HTTPS on `:443`).

### 1a. Allow rootless binding to ports 80 and 443

Rootless containers using `Network=host` share the host network namespace, so binding ports below `1024` requires lowering `net.ipv4.ip_unprivileged_port_start`. Run as `root`:

```sh
R=/opt/rootless-stack/openccu-lite
install -m 0644 "$R/host/sysctl.d/90-openccu-unprivileged-ports.conf" /etc/sysctl.d/
sysctl --system
```

> **Multi-tenant hosts:** Lowering `ip_unprivileged_port_start` allows any local user to bind ports `>= 80`. To restrict port `80`/`443` strictly to `openccu-svc`, use [rootless-stack/base port reservation](https://github.com/rootless-stack/base#optional-port-reservation).

### 1b. Install the Caddyfile and Quadlet unit

Run as `openccu-svc`:

```sh
sudo -u openccu-svc -H -s
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
cd ~ && umask 077
R=/opt/rootless-stack/openccu-lite

mkdir -p config/caddy caddy-data
cp "$R/config/Caddyfile.example" config/caddy/Caddyfile
cp "$R/quadlet/optional/openccu-caddy.container" .config/containers/systemd/

systemctl --user daemon-reload
systemctl --user restart openccu.service
systemctl --user status openccu-caddy.service
```

By default, `Caddyfile.example` serves plain HTTP on `:80` with `flush_interval -1` (so `lite-rpc` event streams are never buffered) and a loopback-only healthcheck on `127.0.0.1:8188/healthz`.

### 1c. Optional: Enable self-signed HTTPS on `:443`

To serve HTTPS with Caddy's built-in internal CA (`tls internal`):

1. Edit `~/config/caddy/Caddyfile` as `openccu-svc` and uncomment the `https://` block, replacing `ccu.home.arpa` and `192.0.2.10` with your host's LAN DNS name and/or IP address:

   ```caddyfile
   https://ccu.home.arpa, https://192.0.2.10 {
   	tls internal
   	reverse_proxy 127.0.0.1:8183 {
   		flush_interval -1
   	}
   }
   ```

   Because `auto_https disable_redirects` is set in the global options block, `:80` continues to serve HTTP alongside `:443` instead of redirecting automatically. If you want HTTPS only, remove the `:80` block (or replace it with `redir https://{host}{uri}`).

2. Reload Caddy without restarting the container:

   ```sh
   podman kill --signal USR1 openccu-caddy
   ```

3. Caddy stores its generated local CA and leaf certificates persistently in `~/caddy-data`. To avoid browser warnings on LAN clients, you can import the generated root certificate from `~/caddy-data/caddy/pki/authorities/local/root.crt` into your OS/browser trust store.

### 1d. Complete OpenCCU-Lite initial setup

Open `http://<openccu-host>` (or `https://<openccu-host>`) in your browser:

1. Create the OpenCCU-Lite administrator account.
2. Accept the HMSL 2.0 license prompt.
3. *(Optional)* Add `127.0.0.1` to `auth.trusted_proxies` in `~/data/etc/occulite/occulited.json` so login rate-limiting sees real client IPs from Caddy's `X-Forwarded-For` header.

---

## Part 2 — Optional OpenCCU-Loom Bridge (`openccu-loom`)

`homematicip_local`'s direct CCU backend relies on ReGaHSS JSON-RPC, which `openccu-lite` intentionally omits. **[OpenCCU-Loom](https://github.com/SukramJ/openccu-loom)** bridges `openccu-lite`'s `occulited` API and event stream into Home Assistant over REST + WebSocket (no inbound XML-RPC callback ports required inside Home Assistant).

> **Architecture support:** `ghcr.io/rootless-stack/openccu-loom:0` is built multi-arch (`linux/amd64`, `linux/arm64`, and `linux/arm/v7`) and Sigstore/Rekor-signed from [OpenCCU-Loom](https://github.com/SukramJ/openccu-loom) source.

### 2a. Install the Loom config and Quadlet unit

Run as `openccu-svc`:

```sh
sudo -u openccu-svc -H -s
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
cd ~ && umask 077
R=/opt/rootless-stack/openccu-lite

mkdir -p config/loom loom-data
cp "$R/config/loom.yaml.example" config/loom/config.yaml
cp "$R/quadlet/optional/openccu-loom.container" .config/containers/systemd/

systemctl --user daemon-reload
systemctl --user restart openccu.service
systemctl --user status openccu-loom.service
```

Verify the daemon is responding:

```sh
curl -fsS http://127.0.0.1:8119/health
```

> **Backups:** OpenCCU-Loom stores its configuration and encrypted credentials in `~/loom-data/openccu-loom.db`, encrypted with the auto-generated master key at `~/loom-data/secret.key`. Always back up `secret.key` together with `openccu-loom.db`.

---

## Part 3 — Pair OpenCCU-Loom with OpenCCU-Lite

1. Open `http://<openccu-host>:8119/` in your browser. On first run, Loom redirects to `/setup` — create the Loom administrator account and sign in.
2. In the setup wizard (or under **Settings → CCUs → Add CCU**):
   - **Host:** `127.0.0.1`
   - **Port:** `8183` (plain HTTP over host loopback — no TLS certificate fingerprint needed; alternatively, point at your Caddy HTTPS host on port `443` and confirm the displayed SHA-256 certificate fingerprint).
   - Loom probes the endpoint and identifies it as `openccu-lite`.
3. Select **Pair** and pick the access level (**full** is recommended for Home Assistant control; **control-only** or **read-only** if you want tighter scoping). Loom displays a **6-digit pairing code**.
4. In a second tab, open the OpenCCU-Lite Web UI (`http://<openccu-host>` or `https://<openccu-host>`), go to **System → Status**, and approve the 6-digit pairing request.
5. Wait a few seconds for Loom to load your device inventory and verify your Homematic / Homematic IP devices appear in Loom's Config UI.

> **Avoid duplicate entities in Home Assistant:** If you plan to use the **Homematic(IP) Local** Loom backend below, leave **MQTT Discovery** turned **off** in OpenCCU-Loom. Pick exactly one device path per device (either *Homematic(IP) Local* Loom backend **or** *MQTT Discovery*, not both).

---

## Part 4 — Connect Home Assistant (`Homematic(IP) Local for OpenCCU`)

### 4a. Install the integration

1. In Home Assistant, install **Homematic(IP) Local for OpenCCU** (`homematicip_local`) from the Home Assistant Marketplace (or HACS on older Home Assistant releases).
2. Restart Home Assistant.

### 4b. Add the OpenCCU-Loom backend

1. In Home Assistant, go to **Settings → Devices & Services → Add Integration** and search for **Homematic(IP) Local for OpenCCU**.
   *(If Home Assistant is on the same LAN/VLAN and mDNS is enabled, Loom may also appear automatically as a discovery card.)*
2. On the **Select backend** step, choose **OpenCCU-Loom** (marked Beta in `homematicip_local`).
3. Enter your OpenCCU-Loom connection details:
   - **Host:** `<openccu-host>` (the LAN IP address or hostname of the host running `openccu-lite` and `openccu-loom`)
   - **Port:** `8119`
   - **TLS:** off (unless you also reverse-proxied port `8119` over HTTPS)
   - **Credentials:** the Loom administrator username and password you created in Part 3 (or an API token generated in Loom's Config UI)
4. Select the `openccu-lite` central you paired in Part 3 and finish the wizard. One Home Assistant config entry maps to one central in Loom.

### 4c. Switching an existing `homematicip_local` entry

If you are migrating an existing Home Assistant `homematicip_local` entry from a direct CCU / OpenCCU connection to `openccu-lite` + `openccu-loom`, see [docs/migration.md](migration.md#home-assistant-homematicip_local) for the config-entry migration notes and the stale `username`/`password` workaround.

---

## Part 5 — Optional Logic Engine (`openccu-logic`)

If you migrated from a CCU3 or OpenCCU and want to keep existing CCU-style programs and system variables (from `homematic.regadom`) without rewriting them in Home Assistant, deploy `quadlet/optional/openccu-logic.container`. It binds strictly to loopback (`127.0.0.1:8301` for its UI and `127.0.0.1:31310` for the `Logic` RPC interface, which `openccu-loom` and `node-red-contrib-ccu` ≥ 4.14.0 can consume).

1. Create a scoped API token in `occulited` and install the unit as `openccu-svc`:

   ```sh
   sudo -u openccu-svc -H -s
   export XDG_RUNTIME_DIR="/run/user/$(id -u)"
   cd ~ && umask 077
   R=/opt/rootless-stack/openccu-lite

   mkdir -p config/logic logic-data
   podman exec openccu-occulited occulited token create \
     --name logic \
     --scopes rpc:admin,meta:read,meta:write,meta:interface,regadom:read,system:read \
     > config/logic/token
   chmod 0600 config/logic/token

   cp "$R/quadlet/optional/openccu-logic.container" .config/containers/systemd/
   systemctl --user daemon-reload
   systemctl --user restart openccu.service
   ```

2. Uncomment the `handle /addons/logic* { reverse_proxy 127.0.0.1:8301 }` block in `~/config/caddy/Caddyfile` (or add the same route to your external reverse proxy) and reload Caddy (`podman kill --signal USR1 openccu-caddy`).
3. Open `http://<openccu-host>/addons/logic/` (or `https://<openccu-host>/addons/logic/`) to import programs and system variables from `homematic.regadom` or an `.sbk` backup.

---

## Updating Optional Units

All optional units (`openccu-caddy`, `openccu-loom`, and `openccu-logic`) use floating major tags with `AutoUpdate=registry`, so `podman-auto-update.timer` keeps their images current automatically (with Sigstore/Rekor verification applied to `ghcr.io/rootless-stack/*` when the trust policy from [docs/host-setup.md](host-setup.md#enforcing-sigstore-and-rekor-image-signatures) is installed). See [docs/host-setup.md](host-setup.md#host-firewall-configuration) for required host firewall ports.

When updating unit files from this repository:

```sh
git -C /opt/rootless-stack/openccu-lite pull
# As openccu-svc, copy only the optional units you installed:
cp /opt/rootless-stack/openccu-lite/quadlet/optional/openccu-caddy.container ~/.config/containers/systemd/
cp /opt/rootless-stack/openccu-lite/quadlet/optional/openccu-loom.container ~/.config/containers/systemd/
systemctl --user daemon-reload && systemctl --user restart openccu.service
```
