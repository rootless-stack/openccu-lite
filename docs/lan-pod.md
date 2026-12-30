# Experimental private LAN pod

Use this variant to test a private network for the OpenCCU core.
The default deployment still uses host networking. No macvlan, image rebuild
or data migration is required. Switching modes interrupts service.

## Network layout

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

`occulited`, `hmipserver`, `rfd` and `hs485d` share private loopback. Podman
uses rootless pasta. Compose uses a dedicated bridge and the `lan` service
owns the namespace. Both allow outbound traffic. The only published port is
host `127.0.0.1:8183` → private `18183`. A Tcl TCP relay in the existing
OpenCCU image forwards to `127.0.0.1:8183` inside the namespace because
occulited requires loopback. Keep the default OCCULITED_LISTEN. Do not attach
other services to the Compose bridge. The relay accepts connections from
that bridge and occulited sees the relay as a loopback peer.

Caddy, Loom and hmlangw retain host networking. The radio-init container also
retains host networking to read the board MAC used for radio identity.
Internal RPC, callbacks and the bmcond administration API remain private.

## Radio connections

`bmcond` connects a radio to a daemon through a pseudo-terminal (PTY).
The hardware connection and the choice of daemon are independent. The
diagram shows alternative paths for one radio.

```mermaid
flowchart TB
    USB["USB radio or adapter"] ---|libusb| BM[bmcond]
    Serial["GPIO or USB serial"] ---|UART| BM
    Ethernet["HB-RF-ETH"] ---|UDP| BM
    TCP["TCP radio bridge"] ---|TCP| BM
    BM ---|Direct PTY| Direct["hmipserver · HmIP only"]
    BM ---|PTY with UDS patches| Multi[multimacd]
    Multi ---|HmIP socket| IP["hmipserver · HmIP-RF"]
    Multi ---|BidCoS socket| RF["rfd · BidCoS-RF"]
```

- **Direct HmIP** runs `bmcond` inside the `hmipserver` container.
- **Dual protocol** runs `bmcond` inside the `multimacd` container. With a
  compatible radio, `multimacd` serves both clients over separate Unix domain
  sockets (UDS). This path requires the image and overrides from
  `feat/multimacd-uds`. The LAN pod alone does not enable it.

The standard kernel-driver setup uses device nodes instead. In LAN gateway
mode, `hmlangw` uses `multimacd` while `rfd`, `hmipserver` and `hs485d` stay off.

The container running `bmcond` needs access to the selected transport.
For USB or UART, pass through the device (e.g. HmIP-RFUSB, HB-RF-USB,
HB-RF-USB-2 or a serial port). For UDP or TCP, that container
needs network access. The default `multimacd` unit uses `Network=none`.
See [bmcond transports](../vendor/bmcond/README.md) for adapter options.

## Compatibility limits

- **LAN auto-discovery does not work in private pod mode.** Outbound mDNS
  (`_raw-uart._udp.local.` on UDP 5353 for HB-RF-ETH) and eQ-3 discovery
  (UDP 43439 for HM-LGW / HmIP-HAP) queries leave the `pasta` pod, but
  unicast UDP replies from LAN devices are not delivered back to the pod's
  ephemeral socket. As a result, HB-RF-ETH **Find** and **LAN devices → Scan**
  return no results, and the UI can show namespace addresses.
- **Manual IP entry works for unicast access.** Entering an HB-RF-ETH IP
  address manually reaches `http://<ip>/sysinfo.json` directly from inside
  the pod (verified end-to-end with the discovery simulator in
  `tests/discovery/`). Outbound unicast connections to LAN gateways or
  HB-RF-ETH (`bmcond -E <ip>`) are expected to work the same way, though live
  radio operation with real HAP, DRAP, HB-RF-ETH and classic LAN gateway
  hardware has not been verified yet. Use host mode if LAN auto-discovery or
  legacy XML-RPC ports are required.
- Loom discovery is independent of the eQ-3 broadcasts and SSDP inside
  occulited.
- **Optional Logic add-on:** `openccu-logic` binds its UI (`127.0.0.1:8301`)
  and `"Logic"` RPC interface (`127.0.0.1:31310`) on loopback only, so it
  cannot stay on host networking while `occulited` is in the private pod. To
  use Logic with the private pod, run `openccu-logic` **inside** `openccu-lan.pod`
  (install `member.conf` into `openccu-logic.container.d/lan.conf` and
  uncomment `PublishPort=127.0.0.1:8301:18301` in `openccu-lan.pod`);
  `relay.tcl` forwards `18301 → 127.0.0.1:8301` for Caddy.

## Quadlet

Start from an installed stack. As the service user, from the checkout root,
with Podman 5.4+ and pasta installed, run the following.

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
systemctl --user daemon-reload
systemctl --user start openccu.service
podman pod inspect openccu-lan
systemctl --user status openccu-lan-pod openccu-relay openccu-occulited openccu-hmipserver
```

To roll back, stop the stack before removing the pod definition so systemd
can release port 8183. Keep all existing radio drop-ins.

```sh
units="$HOME/.config/containers/systemd"
systemctl --user stop openccu.service
for member in occulited hmipserver rfd hs485d; do
    rm -f "$units/openccu-$member.container.d/lan.conf"
done
rm -f "$units/openccu-lan.pod" "$units/openccu-relay.container" "$HOME/config/relay.tcl"
systemctl --user daemon-reload
systemctl --user start openccu.service
```

## Compose

Apply the LAN override last. Keep the same project, data directory and radio
options throughout. Stop the old deployment first, without deleting persistent data. The base file sets the two runtime tmpfs
volumes to the configured UID and GID and disables Docker copy-up. If Docker
asks to recreate the existing `openccu-run` and `openccu-var` tmpfs volumes
to apply these options, these contain only transient state. Keep the
`/usr/local` data bind mount intact.

```sh
docker compose -f docker-compose.yml down
docker compose -f docker-compose.yml -f compose.lan.yml up -d
```

For bmcond, include the configured radio override immediately after the base
file on every command, for example
`docker compose -f docker-compose.yml -f compose.bmcond.example.yml -f compose.lan.yml up -d`.
For example, if the GPIO radio uses `/dev/ttyAMA0`, pass that device through and
set `BMCOND_ARGS="-t /dev/ttyAMA0 --start-app"`. To roll back, run `down`
with the same files, then `up -d` without `compose.lan.yml`.

## Verify

1. Compare `curl -fsS http://127.0.0.1:8183/api/meta/v1/version` on the host
   with the same request inside openccu-occulited. Check the expected HmIP
   interface appears after startup.
2. Check Caddy login and Loom connectivity. Operate a test device from Home
   Assistant and confirm a physical change returns as a live event.
3. Restart the stack and repeat. Check radio identity and existing pairings.
   Inspect host listeners with `ss -lntp`. Only the API forward should be
   present from the pod, with no host listener for 8184, 9126, 32010 or 39292.
