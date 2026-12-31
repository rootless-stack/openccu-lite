# Private LAN Pod

Runs the core OpenCCU daemons inside a private network namespace instead of `Network=host`. No `macvlan`, image rebuild, or data migration is required; switching modes briefly interrupts service.

## Network Layout

```mermaid
flowchart TB
    Browser[LAN browser] --> Caddy
    HA[Home Assistant] <--> Loom
    Remote[Remote CCU] <--> Gateway

    subgraph Host["Host"]
        Caddy[Caddy] --> Port["Quadlet host 127.0.0.1:8183"]
        Loom[OpenCCU-Loom] --> Port
        Gateway["hmlangw"]
        Init["radio-init"]
    end

    subgraph Core["Private pod"]
        Relay["Caddy · TCP 8080"] --> API["occulited · 127.0.0.1:8183"]
        API <-->|RPC and callbacks| IP["hmipserver"]
        API <-->|RPC and callbacks| RF["rfd"]
        API <-->|RPC and callbacks| Wired["hs485d"]
    end

    Port --> Relay
    Init -. shared radio plan .-> API
```

- `occulited`, `hmipserver`, `rfd`, and `hs485d` share a private loopback namespace (`pasta` in Podman; a dedicated bridge owned by `lan` in Compose).
- Caddy listens on private port 8080 and streams requests to loopback `127.0.0.1:8183`. It owns the Compose namespace independently of API restarts. The Podman pod owns its namespace. Each daemon retains its own container and health checks.
- Quadlets publish only `127.0.0.1:8183` by default. Keep this binding local. The inner proxy trusts forwarded headers from the host through the private pasta gateway. Compose publishes `127.0.0.1:8080` and only trusts loopback by default. For a TLS frontend set `OPENCCU_TRUSTED_PROXIES` to its exact source IP as seen by Caddy. Do not attach unrelated containers to the bridge.
- The optional host Caddy, Loom, dual-radio bmcond (Unix sockets only), hmlangw and radio-init (host MAC for radio identity) retain host networking.

## Radio Connections

```mermaid
flowchart TB
    USB["USB adapter"] ---|libusb| BM[bmcond]
    Serial["UART"] ---|serial| BM
    Ethernet["HB-RF-ETH"] ---|UDP| BM
    BM ---|Direct PTY| Direct["hmipserver · HmIP only"]
    BM ---|Unix sockets + Go PTY bridge| Dual["rfd + hmipserver · Dual radio"]
```

- **Driverless dual-radio:** runs `openccu-bmcond` serving Unix sockets to `rfd` and `hmipserver` via private PTY bridges (see [docs/radio-modules.md](radio-modules.md#dual-radio-bidcos-rf--hmip-rf)).
- **Driverless HmIP-only:** runs `bmcond` inside `openccu-hmipserver`.
- **Standard (`piVCCU`):** uses `/dev/raw-uart*` and `/dev/eq3loop` device nodes. In `HMLGW` mode, `hmlangw` pairs with `multimacd` while `rfd`, `hmipserver`, and `hs485d` stay off.

## Compatibility Limits

- **No LAN auto-discovery:** Outbound mDNS (`UDP 5353` for HB-RF-ETH) and eQ-3 discovery (`UDP 43439` for HM-LGW / HmIP-HAP) leave the `pasta` pod, but unicast replies are not routed back. **Find** and **LAN devices → Scan** return empty.
- **Manual IP entry works for unicast:** Direct HTTP/UDP connections to an entered IP (e.g. `bmcond -E <ip>`) work from inside the pod (verified with `tests/discovery/`; live hardware soak-testing with HAP/DRAP/HM-LGW in pod mode is still pending). Use host mode if you need LAN auto-discovery or legacy XML-RPC ports.
- **Optional `openccu-logic`:** Join the shared pod with `member.conf`. OpenCCU proxies access from **Add-ons** and publishes the Logic RPC interface through lite-rpc. See [the Logic setup](home-assistant.md#part-5--optional-logic-engine-openccu-logic).

## Docker Compose

Private networking is the default. When upgrading, first stop the old project with its original files, then remove `-f compose.lan.yml` from your commands. Keep any radio overrides. Existing proxies using host port 8183 can set `OPENCCU_HTTP_BIND=127.0.0.1:8183` in `.env`.

For host networking, stop the project and apply `compose.host.yml` last. The API then listens directly on `127.0.0.1:8183`. To switch back, run `down` with the same files and omit the host override on startup.

```sh
docker compose down
docker compose -f docker-compose.yml -f compose.host.yml up -d
```

## Rootless Podman Quadlets

Requires Podman 5.4+ and `pasta`. From the repo root as `openccu-svc`:

```sh
set -eu
units="$HOME/.config/containers/systemd"
systemctl --user stop openccu.service
install -Dm644 quadlet/lan/caddy/Caddyfile "$HOME/config/lan-caddy/Caddyfile"
for unit in openccu-lan.pod openccu-relay.container; do
    install -m 0644 "quadlet/lan/$unit.example" "$units/$unit"
done
for member in occulited hmipserver rfd hs485d; do
    install -Dm644 quadlet/lan/member.conf "$units/openccu-$member.container.d/lan.conf"
done
systemctl --user daemon-reload && systemctl --user start openccu.service
podman pod inspect openccu-lan
```

**Rollback:**

```sh
units="$HOME/.config/containers/systemd"
systemctl --user stop openccu.service
for member in occulited hmipserver rfd hs485d; do
    rm -f "$units/openccu-$member.container.d/lan.conf"
done
rm -f "$units/openccu-lan.pod" "$units/openccu-relay.container" "$HOME/config/lan-caddy/Caddyfile"
systemctl --user daemon-reload && systemctl --user start openccu.service
```

## Verify

For default Compose, substitute host port 8080 in the checks below. The API inside the shared namespace stays on 8183.

1. Confirm `curl -fsS http://127.0.0.1:8183/api/meta/v1/version` on the host matches inside `openccu-occulited`.
2. Check Caddy login, Loom connectivity, and live device events in Home Assistant.
3. Run `ss -lntp` on the host: only `127.0.0.1:8183` should appear from the pod (no host listeners for `8184`, `9126`, `32010`, or `39292`).
