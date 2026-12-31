# Experimental Private LAN Pod

Runs the core OpenCCU daemons inside a private network namespace instead of `Network=host`. No `macvlan`, image rebuild, or data migration is required; switching modes briefly interrupts service.

## Network Layout

```mermaid
flowchart TB
    Browser[LAN browser] --> Caddy
    HA[Home Assistant] <--> Loom
    Remote[Remote CCU] <--> Gateway

    subgraph Host["Host"]
        Caddy[Caddy] --> Port["Host 127.0.0.1:8183"]
        Loom[OpenCCU-Loom] --> Port
        Gateway["hmlangw"]
        Init["radio-init"]
    end

    subgraph Core["Private pod"]
        Relay["Tcl relay · TCP 18183"] --> API["occulited · 127.0.0.1:8183"]
        API <-->|RPC and callbacks| IP["hmipserver"]
        API <-->|RPC and callbacks| RF["rfd"]
        API <-->|RPC and callbacks| Wired["hs485d"]
    end

    Port --> Relay
    Init -. shared radio plan .-> API
```

- `occulited`, `hmipserver`, `rfd`, and `hs485d` share a private loopback namespace (`pasta` in Podman; a dedicated bridge owned by `lan` in Compose).
- The only published port is host `127.0.0.1:8183` → private `18183`, where `relay.tcl` forwards to `127.0.0.1:8183` inside the pod (keeping `OCCULITED_LISTEN` on loopback). Do not attach unrelated containers to the Compose bridge.
- `Caddy`, `Loom`, `hmlangw`, and `radio-init` (which reads the host MAC for radio identity) remain on host networking. Internal RPC, callbacks, and `bmcond`'s admin API stay private.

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
- **Optional `openccu-logic`:** Binds loopback only (`127.0.0.1:8301` UI, `127.0.0.1:31310` RPC), so it must run **inside** `openccu-lan.pod` — install `member.conf` into `openccu-logic.container.d/lan.conf` and uncomment `PublishPort=127.0.0.1:8301:18301` in `openccu-lan.pod` (`relay.tcl` forwards `18301 → 127.0.0.1:8301`).

## Docker Compose

Layer `compose.lan.yml` **last** (after any `bmcond` override). Stop the previous deployment first; if Docker asks to recreate the transient `openccu-run` / `openccu-var` tmpfs volumes, allow it (persistent data under `/usr/local` is untouched):

```sh
docker compose -f docker-compose.yml down
docker compose -f docker-compose.yml -f compose.lan.yml up -d
# With bmcond (dual or HmIP-only):
# docker compose -f docker-compose.yml -f compose.bmcond-dual.example.yml -f compose.lan.yml up -d
```

To roll back, run `down` with the same `-f` files, then `up -d` without `compose.lan.yml`.

## Rootless Podman Quadlets

Requires Podman 5.4+ and `pasta`. From the repo root as `openccu-svc`:

```sh
set -eu
units="$HOME/.config/containers/systemd"
systemctl --user stop openccu.service
install -m 0644 quadlet/lan/relay.tcl "$HOME/config/relay.tcl"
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
rm -f "$units/openccu-lan.pod" "$units/openccu-relay.container" "$HOME/config/relay.tcl"
systemctl --user daemon-reload && systemctl --user start openccu.service
```

## Verify

1. Confirm `curl -fsS http://127.0.0.1:8183/api/meta/v1/version` on the host matches inside `openccu-occulited`.
2. Check Caddy login, Loom connectivity, and live device events in Home Assistant.
3. Run `ss -lntp` on the host: only `127.0.0.1:8183` should appear from the pod (no host listeners for `8184`, `9126`, `32010`, or `39292`).
