#!/bin/sh
set -eu
units=$(mktemp -d)
trap 'rm -rf "$units"' EXIT
cp quadlet/lan/openccu-lan.pod.example "$units/openccu-lan.pod"
for service in occulited hmipserver rfd hs485d; do
    unit="openccu-$service.container"
    cp "quadlet/$unit" "$units/"
    mkdir "$units/$unit.d"
    cp quadlet/lan/member.conf "$units/$unit.d/lan.conf"
done
cp quadlet/lan/openccu-relay.container.example "$units/openccu-relay.container"
cp quadlet/drop-ins/openccu-hmipserver-bmcond.conf.example "$units/openccu-hmipserver.container.d/bmcond.conf"
"${ENGINE:-podman}" run --rm -v "$units:/units:ro" -e QUADLET_UNIT_DIRS=/units \
    "$PODMAN" /usr/libexec/podman/quadlet -dryrun -user >"$units/result"
grep '^ExecStartPre=.*pod create' "$units/result" | grep -q -- '--publish 127.0.0.1:8183:8080 --network pasta'
grep '^ExecStart=.*podman run' "$units/result" >"$units/members"
test "$(grep -c -- '--pod-id-file %t/openccu-lan-pod.pod-id' "$units/members")" = 5
grep -q BMCOND_ARGS "$units/members"
if grep -E -- '--network|--userns|--publish|OCCULITED_LISTEN' "$units/members"; then
    exit 1
fi

# Check the merged configs, including Docker's copy-up setting for shared tmpfs.
check_compose() {
    docker compose -f docker-compose.yml "$@" config --format json |
        jq -e '
            .services as $s |
            all(["occulited","rfd","hmipserver","hs485d"][];
                $s[.].network_mode == "service:lan") and
            ($s["radio-init"].network_mode == "host") and
            ([$s[].ports[]? | [.host_ip,.published,.target]] | sort) == ([["127.0.0.1","8080",8080],["127.0.0.1","24224",24224]] | sort) and
            all($s[].volumes[]? | select(.type == "volume"); .volume.nocopy == true)
        ' >/dev/null
}
check_compose
check_compose -f compose.bmcond.example.yml
check_compose -f compose.bmcond-dual.example.yml
