#!/bin/sh
# validate.sh <image> <local ref> — per-arch pre-push validation for
# ghcr.io/rootless-stack/openccu-lite and ghcr.io/rootless-stack/openccu-loom
# (called by rootless-stack/.github build-image.yml before promotion).
set -eu

image=$1
ref=$2

RUNTIME="${CONTAINER_RUNTIME:-podman}"

if [ "$image" = "openccu-loom" ]; then
    "$RUNTIME" run --rm \
        --security-opt label=disable \
        --read-only \
        --cap-drop=ALL \
        --security-opt no-new-privileges \
        "$ref" version | grep -q 'openccu-loom'
    exit 0
fi

if [ "$image" = "openccu-hmm" ]; then
    "$RUNTIME" run --rm --network none --read-only --cap-drop=ALL \
        --security-opt no-new-privileges "$ref" --version | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'
    exit 0
fi

if [ "$image" = "openccu-logic" ]; then
    "$RUNTIME" run --rm \
        --security-opt label=disable \
        --read-only \
        --cap-drop=ALL \
        --security-opt no-new-privileges \
        "$ref" -version | grep -q '.'
    exit 0
fi

if [ "$image" != "openccu-lite" ]; then
    echo "unexpected image name: $image" >&2
    exit 1
fi

run_check() {
    "$RUNTIME" run --rm --entrypoint "" --security-opt label=disable "$@"
}

# 1. Verify container user UID/GID matches Quadlet UserNS=keep-id:uid=1000,gid=1000
# shellcheck disable=SC2016
run_check "$ref" sh -eu -c '
    test "$(id -u openccu)" = "1000"
    test "$(id -g openccu)" = "1000"
'

# 2. Verify all multi-radio binaries, JARs, Tcl shims, templates, scripts, and shared libraries
# shellcheck disable=SC2016
run_check "$ref" sh -eu -c '
    for bin in \
        /usr/bin/occulited \
        /usr/bin/flash-hmcfgusb \
        /usr/bin/bmcond-probe \
        /usr/bin/uds-pty-bridge \
        /usr/bin/busmatic-concentrator \
        /sbin/reboot \
        /bin/detect_radio_module \
        /bin/multimacd \
        /bin/rfd \
        /bin/hs485d \
        /bin/hs485dLoader \
        /bin/hmlangw \
        /bin/eq3configcmd \
        /bin/crypttool \
        /bin/SetInterfaceClock \
        /bin/createBackup.sh \
        /bin/restoreBackup.sh \
        /bin/tclsh; do
        test -x "$bin" || { echo "missing executable: $bin" >&2; exit 1; }
    done

    for wrapper in \
        run-bmcond.sh \
        radio-health.sh \
        compose-start.sh \
        run-radio-init.sh \
        run-multimacd.sh \
        run-rfd.sh \
        run-hmipserver.sh \
        run-hs485d.sh \
        run-hmlangw.sh \
        run-occulited.sh; do
        test -x "/usr/libexec/openccu-lite/$wrapper" || {
            echo "missing wrapper: $wrapper" >&2
            exit 1
        }
    done

    java -version >/dev/null 2>&1

    for file in \
        /boot/VERSION \
        /opt/HMServer/HMIPServer.jar \
        /opt/HMServer/HMServer.jar \
        /opt/HMServer/coupling/ESHBridge.jar \
        /opt/HmIP/hmip-copro-update.jar \
        /opt/HMServer/pages/GroupChooseDialog.ftl \
        /opt/HMServer/pages/GroupConfigureDialog.ftl \
        /opt/HMServer/pages/GroupEditPage.ftl \
        /opt/HMServer/pages/GroupListPage.ftl \
        /usr/lib/openccu-lite/libbindlo.so \
        /usr/lib/openccu-lite/libNRJavaSerial.so \
        /usr/lib/openccu-lite/tclrega.so \
        /usr/lib/openccu-lite/tclrpc.so \
        /www/config/devdescr/DEVDB.tcl \
        /etc/occulite/catalog.json \
        /etc/hmipserver.default \
        /etc/config_templates/rfd.conf \
        /etc/config_templates/multimacd.conf \
        /etc/config_templates/InterfacesList.xml \
        /etc/config_templates/log4j2.xml \
        /etc/config_templates/crRFD.conf \
        /usr/share/openccu-lite/licenses/HMSL2.txt; do
        test -f "$file" || { echo "missing file: $file" >&2; exit 1; }
    done

    for elf in \
        /bin/detect_radio_module \
        /bin/multimacd \
        /bin/rfd \
        /bin/hs485d \
        /bin/hs485dLoader \
        /bin/hmlangw \
        /bin/eq3configcmd \
        /bin/crypttool \
        /bin/SetInterfaceClock \
        /usr/bin/flash-hmcfgusb \
        /usr/bin/bmcond-probe \
        /usr/bin/uds-pty-bridge \
        /usr/bin/busmatic-concentrator \
        /usr/lib/openccu-lite/libbindlo.so \
        /usr/lib/openccu-lite/libNRJavaSerial.so \
        /usr/lib/openccu-lite/tclrega.so \
        /usr/lib/openccu-lite/tclrpc.so; do
        if ldd "$elf" | grep -q "not found"; then
            echo "missing shared library for $elf:" >&2
            ldd "$elf" >&2
            exit 1
        fi
    done

    if grep -Eq "^[[:space:]]*Legacy\.RemoveUnreachableClients[[:space:]]*=" /etc/config_templates/crRFD.conf; then
        echo "/etc/config_templates/crRFD.conf must not set Legacy.RemoveUnreachableClients" >&2
        exit 1
    fi

    /bin/tclsh /dev/stdin <<EOF
load /lib/tclrpc.so
load /lib/tclrega.so
package require HomeMatic
EOF
'

# 3. Radioless end-to-end smoke test under read-only + DropCapability=ALL
# shellcheck disable=SC2016
run_check \
    --read-only \
    --cap-drop=ALL \
    --security-opt no-new-privileges \
    --tmpfs /usr/local:rw,noexec,nosuid,nodev,mode=1777,size=32m \
    --tmpfs /run/occulite:rw,noexec,nosuid,nodev,mode=1777,size=16m \
    --tmpfs /var:rw,noexec,nosuid,nodev,mode=1777,size=32m \
    --tmpfs /tmp:rw,noexec,nosuid,nodev,mode=1777,size=16m \
    "$ref" sh -eu -c '
    mkdir -p /usr/local/etc/config/crRFD /usr/local/etc/occulite
    printf "occulite.hmip.adapter=none\n" >/usr/local/etc/config/crRFD/hmip_user.conf
    printf "# occulite.bidcos.module=none\n" >/usr/local/etc/config/rfd.conf

    /usr/libexec/openccu-lite/run-radio-init.sh

    test -e /run/occulite/radio/hmipserver.enabled
    test ! -e /run/occulite/radio/multimacd.enabled
    test ! -e /run/occulite/radio/rfd.enabled
    grep -q "HMServer.jar" /run/occulite/radio/hmipserver.env
    grep -q "VirtualDevices" /usr/local/etc/config/InterfacesList.xml

    /usr/libexec/openccu-lite/run-occulited.sh &
    pid=$!
    trap "kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true" EXIT

    i=0
    while [ "$i" -lt 30 ]; do
        if curl -fsS -m 2 http://127.0.0.1:8183/api/meta/v1/version >/dev/null 2>&1; then
            break
        fi
        i=$((i + 1))
        sleep 1
    done
    curl -fsS -m 5 http://127.0.0.1:8183/api/meta/v1/version | grep -q "capabilities"
    curl -fsS -m 5 -X POST \
        -H "Content-Type: application/json" \
        -d "{\"method\":\"Event.poll\",\"params\":{\"_session_id_\":\"invalid\"}}" \
        http://127.0.0.1:8183/api/homematic.cgi | grep -q "JSONRPCError"
'

# 4. Generate a dual plan and start each real client against a local test socket.
# shellcheck disable=SC2016
run_check -i --network none --read-only --cap-drop=ALL --security-opt no-new-privileges \
    --memory=512m --hostname localhost --env BMCOND_DUAL=1 \
    --tmpfs /usr/local:rw,noexec,nosuid,nodev,mode=1777,size=32m \
    --tmpfs /run/occulite:rw,noexec,nosuid,nodev,mode=1777,size=16m \
    --tmpfs /var:rw,noexec,nosuid,nodev,mode=1777,size=32m \
    --tmpfs /tmp:rw,noexec,nosuid,nodev,mode=1777,size=16m \
    --tmpfs /run/lock:rw,noexec,nosuid,nodev,mode=1777,size=4m \
    "$ref" sh -eu -c '
    cd /usr/libexec/openccu-lite
    command -v flock
    mkdir -p /usr/local/etc/config /var/bmcond
    cp /etc/config_templates/rfd.conf /etc/config/rfd.conf
    printf "\n[Interface 1]\nType = HMLGW2\nName = test-gateway\n" >>/etc/config/rfd.conf
    # No hardware: the real backend should retry without publishing either
    # port. Its exclusive lock must reject a second backend.
    export BMCOND_ARGS="-t /dev/absent-radio"
    ./run-bmcond.sh &
    backend=$!
    sleep 1
    kill -0 "$backend"
    if ./radio-health.sh bmcond; then exit 1; fi
    if flock -n /var/bmcond/owner.lock true; then exit 1; fi
    kill "$backend"
    # Interrupting the initial connection attempt can return failure.
    wait "$backend" || test "$?" = 1
    unset BMCOND_ARGS
    perl
    grep -q "HM_HMRF_SERIAL=.*PEQ0000001" /var/hm_mode
    grep -q "HM_HMIP_SGTIN=.*3014F711A000040000000A02" /var/hm_mode
    grep -q "HM_HMIP_ADDRESS=.*0x3F0A15" /var/hm_mode
    grep -qx "BidCoS-Address=0x1E0A02" /etc/config/ids
    grep -Eq "\"radio_backend\"[[:space:]]*:[[:space:]]*\"external\"" /run/occulite/radio/plan.json
    for name in BidCos-RF HmIP-RF VirtualDevices; do
        test "$(grep -c "<name>$name</name>" /etc/config/InterfacesList.xml)" = 1
    done
    for name in bmcond rfd hmipserver; do test -e "/run/occulite/radio/$name.enabled"; done
    test ! -e /run/occulite/radio/multimacd.enabled
    grep -qx "Adapter.1.Port=/tmp/radio/mmd_hmip" /var/etc/crRFD.conf
    grep -qx "Legacy.BindAddress=127.0.0.1" /var/etc/crRFD.conf
    if BMCOND_ARGS=conflict ./run-hmipserver.sh; then exit 1; fi
    if BMCOND_DUAL=invalid ./run-rfd.sh; then exit 1; fi
    grep -qx "Name = test-gateway" /var/etc/rfd.conf
    grep -qx "ComPortFile = /tmp/radio/mmd_bidcos" /var/etc/rfd.conf
    grep -qx "ComPortFile = /dev/mmd_bidcos" /etc/config/rfd.conf
    test -f /etc/config/keys
    test -f /etc/config/ids
' <"$(dirname "$0")/dual-clients.pl"
