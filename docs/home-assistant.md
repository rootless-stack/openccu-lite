# Optional Caddy, OpenCCU-Loom, Logic & Home Assistant Setup

Adds the optional companion Quadlets — **Caddy** (LAN HTTP/HTTPS reverse proxy), **OpenCCU-Loom** (Home Assistant bridge), and **Logic** (CCU programs & system variables) — all running rootless as `openccu-svc` (`ReadOnly=true`, `NoNewPrivileges=true`) under `openccu.service`.

```text
Browser (LAN) ──► Caddy (:8080 / optional self-signed :443) ──► occulited (127.0.0.1:8183)
                                                                      ▲
                                                              loopback lite-rpc
                                                                      │
Home Assistant (homematicip_local, Loom backend) ──► OpenCCU-Loom (:8119)
```

> Unless noted as `root`, run all commands below inside a shell as `openccu-svc`:
> ```sh
> sudo -u openccu-svc -H -s
> export XDG_RUNTIME_DIR="/run/user/$(id -u)"
> cd ~ && umask 077
> R=/opt/rootless-stack/openccu-lite
> ```

---

## Part 1 — Optional Caddy Reverse Proxy (`openccu-caddy`)

`occulited` binds strictly to `127.0.0.1:8183`. Deploy `openccu-caddy` if you do not already run a reverse proxy on the host.

### 1a. Only for optional HTTPS, allow rootless binding to port 443 (`root`)

```sh
install -m 0644 /opt/rootless-stack/openccu-lite/host/sysctl.d/90-openccu-unprivileged-ports.conf /etc/sysctl.d/
sysctl --system
```

> **Multi-tenant hosts:** To restrict ports `80`/`443` strictly to `openccu-svc`, see [rootless-stack/base port reservation](https://github.com/rootless-stack/base#optional-port-reservation).

### 1b. Install Caddy (`openccu-svc`)

```sh
mkdir -p config/caddy caddy-data
cp "$R/config/Caddyfile.example" config/caddy/Caddyfile
cp "$R/quadlet/optional/openccu-caddy.container" .config/containers/systemd/
systemctl --user daemon-reload && systemctl --user restart openccu.service
```

`Caddyfile.example` serves HTTP on `:8080` with `flush_interval -1` (unbuffered `lite-rpc` event streams) and a loopback healthcheck on `127.0.0.1:8188/healthz`.

### 1c. Optional: Self-signed HTTPS on `:443`

1. Change `auto_https off` to `auto_https disable_redirects` for local certificate management. Uncomment the `https://` block in `~/config/caddy/Caddyfile`, substituting your LAN hostname/IP:
   ```caddyfile
   https://ccu.home.arpa, https://192.0.2.10 {
   	tls internal
   	reverse_proxy 127.0.0.1:8183 {
   		flush_interval -1
   	}
   }
   ```
   *(Remove the `:8080` block or replace it with `redir https://{host}{uri}` for HTTPS-only.)*
2. Reload Caddy: `podman kill --signal USR1 openccu-caddy`
3. *(Optional)* Import `~/caddy-data/caddy/pki/authorities/local/root.crt` into your OS/browser trust store.

### 1d. Initial setup

Open `http://<openccu-host>:8080` (or `https://`), create the admin account, and accept the HMSL 2.0 license. *(Optional: add `127.0.0.1` to `auth.trusted_proxies` in `~/data/etc/occulite/occulited.json` so login rate-limiting sees real client IPs.)*

---

## Part 2 — Optional OpenCCU-Loom Bridge (`openccu-loom`)

`homematicip_local`'s direct CCU backend requires ReGaHSS, which `openccu-lite` omits. **[OpenCCU-Loom](https://github.com/SukramJ/openccu-loom)** bridges `occulited` into Home Assistant over REST + WebSocket (no inbound XML-RPC callback ports needed).

```sh
mkdir -p config/loom loom-data
cp "$R/config/loom.yaml.example" config/loom/config.yaml
cp "$R/quadlet/optional/openccu-loom.container" .config/containers/systemd/
systemctl --user daemon-reload && systemctl --user restart openccu.service
curl -fsS http://127.0.0.1:8119/health
```

> **Backups:** Always back up `~/loom-data/secret.key` alongside `~/loom-data/openccu-loom.db`.

---

## Part 3 — Pair OpenCCU-Loom with OpenCCU-Lite

1. Open `http://<openccu-host>:8119/` and create the Loom admin account.
2. Add a CCU with **Host** `127.0.0.1` and **Port** `8183` (or your Caddy HTTPS host on `443`).
3. Click **Pair**, pick **full** access (recommended for Home Assistant), and note the **6-digit code**.
4. In OpenCCU-Lite (**System → Status**), approve the pairing code and wait for devices to appear in Loom.

> **Avoid duplicate entities:** Leave **MQTT Discovery** turned **off** in Loom if you use the **Homematic(IP) Local** backend below.

---

## Part 4 — Connect Home Assistant (`homematicip_local`)

1. Install **Homematic(IP) Local for OpenCCU** (`homematicip_local`) and restart Home Assistant.
2. Go to **Settings → Devices & Services → Add Integration → Homematic(IP) Local for OpenCCU** and choose the **OpenCCU-Loom** backend.
3. Connect to `<openccu-host>:8119` (TLS off unless proxied) using your Loom credentials or API token, then select your paired `openccu-lite` central.

Migrating an existing `homematicip_local` entry? See [docs/migration.md](migration.md#home-assistant-homematicip_local).

---

## Part 5 — Optional Logic Engine (`openccu-logic`)

Logic runs CCU programs and system variables. Open it under **Add-ons**
using your OpenCCU account. Logic enforces the account’s permissions.
The UI on port 8301 and the Logic RPC interface on port 31310 stay on
loopback. OpenCCU proxies the UI and exposes the interface via lite-rpc.

For Compose, create `logic-data` with the configured OpenCCU UID and GID.
Add `-f compose.logic.yml` to the Compose command. In host networking
mode also set `OPENCCU_LOGIC_NETWORK=host`.

For Quadlets, run as `openccu-svc`:

```sh
units="$HOME/.config/containers/systemd"
mkdir -p "$HOME/logic-data"
install -m 0644 "$R/quadlet/optional/openccu-logic.container" "$units/"
install -Dm0644 "$R/quadlet/drop-ins/openccu-occulited-logic.conf.example" \
  "$units/openccu-occulited.container.d/logic.conf"
# Private networking only
install -Dm0644 "$R/quadlet/lan/member.conf" "$units/openccu-logic.container.d/lan.conf"
systemctl --user daemon-reload && systemctl --user restart openccu.service
```

OpenCCU creates Logic’s scoped API credential in a runtime directory.
Existing installations should remove the old Caddy rule for
`/addons/logic*` and the optional `127.0.0.1:8301:18301` port mapping. Keep
the profile in `logic-data`. If you previously supplied a custom
`-conf-dir`, copy that directory to `logic-data/config` while Logic
is stopped. The new unit uses that directory for programs and variables.
To disable Logic, stop its unit, remove the unit and the
`occulited` drop-in, then reload systemd and restart the stack.

---

## Updating Optional Units

Caddy uses a pinned digest. Other optional units use floating major tags with `AutoUpdate=registry`. For host firewall ports and Sigstore/Rekor verification, see [docs/host-setup.md](host-setup.md).

```sh
git -C /opt/rootless-stack/openccu-lite pull
# As openccu-svc, copy only the optional units you installed:
cp "$R/quadlet/optional/openccu-caddy.container" .config/containers/systemd/
cp "$R/quadlet/optional/openccu-loom.container" .config/containers/systemd/
systemctl --user daemon-reload && systemctl --user restart openccu.service
```

## Homematic Manager

Homematic Manager runs as a separate unprivileged container. Open it from
**Addons** while signed into OpenCCU-Lite as an administrator. Its loopback
listener on port 8090 stays in the OpenCCU namespace. The core gates access
with the OpenCCU session and supplies a scoped lite-rpc token through a
runtime file. The Manager profile lives in the OpenCCU data directory at
`hmm/`.

For Compose, create the profile directory with the configured OpenCCU UID and
GID and add `-f compose.hmm.yml` to the Compose command. In host networking
mode also set `OPENCCU_HMM_NETWORK=host`. Both images must be available to
the container engine.

For Quadlets, create `~/data/hmm` as `openccu-svc` and install
`optional/openccu-hmm.container`. Install
`drop-ins/openccu-occulited-hmm.conf.example` as
`openccu-occulited.container.d/hmm.conf`. In private mode also install
`quadlet/lan/member.conf` as `openccu-hmm.container.d/lan.conf`. Reload
systemd and restart the stack. For rollback, stop the stack, remove the
Manager unit and both drop-ins, then reload and start the stack. Keep the
profile directory to reuse it when re-enabling the Manager.

The System menu focuses on radio interfaces, LAN devices, keys, trust,
users, logs, backups and device firmware. Appliance network, firewall,
service and storage administration belongs to the container host.
