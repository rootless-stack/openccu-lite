# Experimental private LAN pod

Use this variant to test a local radio, including GPIO UART with bmcond.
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

    subgraph Core["Private namespace"]
        Relay["Tcl relay · TCP 18183"] --> API["occulited · 127.0.0.1:8183"]
        API <-->|RPC and callbacks| IP["hmipserver"]
        API <-->|RPC and callbacks| RF["rfd"]
        API <-->|RPC and callbacks| Wired["hs485d"]
    end

    Port --> Relay
    Init -. shared radio plan .-> API
    IP -. bmcond on Pi 5 .-> UART["GPIO UART · /dev/ttyAMA0"]
    RF -. device .-> Multi["multimacd · no network"]
    IP -. device .-> Multi
    Gateway -. device .-> Multi
```

Solid arrows show network traffic. Dotted arrows show shared files or device
access. The radio plan selects which daemons run. The Pi 5 GPIO setup uses
bmcond inside `hmipserver` and skips `multimacd`. In LAN gateway mode,
`hmlangw` uses `multimacd` while `rfd`, `hmipserver` and `hs485d` stay off.

`occulited`, `hmipserver`, `rfd` and `hs485d` share private loopback. Podman
uses rootless pasta. Compose uses a dedicated bridge and the `lan` service
owns the namespace. Both allow outbound traffic. The only published port is
host `127.0.0.1:8183` → private `18183`. A Tcl TCP relay in the existing
OpenCCU image forwards to `127.0.0.1:8183` inside the namespace because
occulited requires loopback. Keep the default OCCULITED_LISTEN. Do not attach
other services to the Compose bridge. The relay accepts connections from
that bridge and occulited sees the relay as a loopback peer.

Caddy, Loom and hmlangw retain host networking. The radio-init oneshot also
retains host networking to read the board MAC used for radio identity.
multimacd retains its device-only network mode. Internal RPC, callbacks and
the bmcond administration API remain private.

## Compatibility limits

- Loom discovery is independent of the eQ-3 broadcasts and SSDP inside
  occulited. Do not rely on CCU discovery or LAN device configuration in
  private mode. The UI can show namespace addresses.
- HAP, DRAP, HB-RF-ETH and classic LAN gateways have not been verified.
  Use host mode if these are required. No legacy XML-RPC ports are published.
- The optional Logic add-on requires shared loopback for RPC and its UI.
  Keep host mode if using Logic. A host-based Logic installation cannot
  register its loopback RPC endpoint in the private namespace.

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
For a GPIO radio the bmcond override must pass through `/dev/ttyAMA0` and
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
