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
        /usr/bin/busmatic-concentrator \
        /usr/bin/uds-pty-bridge \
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
        /usr/bin/busmatic-concentrator \
        /usr/bin/uds-pty-bridge \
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
    curl -fsS -m 5 http://127.0.0.1:8183/api/meta/v1/version >/dev/null
    curl -fsS -m 5 -X POST \
        -H "Content-Type: application/json" \
        -d "{\"method\":\"Event.poll\",\"params\":{\"_session_id_\":\"invalid\"}}" \
        http://127.0.0.1:8183/api/homematic.cgi | grep -q "JSONRPCError"
'

# 4. Exercise the bridge without physical radio hardware.
run_check -i --network none --read-only --cap-drop=ALL --security-opt no-new-privileges \
    --tmpfs /tmp:rw,noexec,nosuid,nodev,mode=1777,size=16m \
    "$ref" perl <"$(dirname "$0")/uds-bridge.pl"

# 5. Exercise the rendered dual-protocol plan and real daemon startup.
# shellcheck disable=SC2016
run_check -i --network none --read-only --cap-drop=ALL --security-opt no-new-privileges \
    --memory=512m \
    --tmpfs /usr/local:rw,noexec,nosuid,nodev,mode=1777,size=32m \
    --tmpfs /run/occulite:rw,noexec,nosuid,nodev,mode=1777,size=16m \
    --tmpfs /var:rw,noexec,nosuid,nodev,mode=1777,size=32m \
    --tmpfs /tmp:rw,noexec,nosuid,nodev,mode=1777,size=16m \
    --tmpfs /run/lock:rw,noexec,nosuid,nodev,mode=1777,size=4m \
    --hostname localhost --env MULTIMACD_UDS=1 "$ref" sh -eu -c '
    cd /usr/libexec/openccu-lite
    mkdir -p /usr/local/etc/config
    cp /etc/config_templates/rfd.conf /etc/config/rfd.conf
    printf "\n[Interface 1]\nType = HMLGW2\nName = test-gateway\n" >>/etc/config/rfd.conf
    for disabled in 0 no false; do
        MULTIMACD_UDS="$disabled" ./run-multimacd.sh
        MULTIMACD_UDS="$disabled" ./run-rfd.sh
    done
    ./run-radio-init.sh
    ./run-radio-init.sh
    for name in BidCos-RF HmIP-RF VirtualDevices; do
        test "$(grep -c "<name>$name</name>" /etc/config/InterfacesList.xml)" = 1
    done
    grep -qx "Adapter.1.Port=/tmp/radio/mmd_hmip" /var/etc/crRFD.conf
    grep -qx "Legacy.BindAddress=127.0.0.1" /var/etc/crRFD.conf
    if BMCOND_ARGS=conflict ./run-hmipserver.sh; then exit 1; fi
    if MULTIMACD_UDS=invalid ./run-rfd.sh; then exit 1; fi
    echo 1 >/var/status/multimacd.status
    if ./run-multimacd.sh; then exit 1; fi
    test ! -e /var/status/multimacd.status

    # Without a radio, upstream still creates sockets. This is not readiness.
    /bin/multimacd -f /var/etc/multimacd.conf -l 2 -c >/tmp/mmd.log 2>&1 &
    mmd=$!
    install -d -m 0700 /tmp/radio
    echo "$mmd" >/tmp/radio/daemon.pid
    for i in $(seq 1 10); do
        if [ -S /var/mmd/mmd_bidcos.sock ] && [ -S /var/mmd/mmd_hmip.sock ]; then break; fi
        sleep 1
    done
    test -S /var/mmd/mmd_bidcos.sock
    test -S /var/mmd/mmd_hmip.sock
    if ./radio-health.sh multimacd; then exit 1; fi
    echo 999999 >/var/status/multimacd.status
    if ./radio-health.sh multimacd; then exit 1; fi
    echo "$mmd" >/var/status/multimacd.status
    ./radio-health.sh multimacd

    perl
    # Test the launchers sequentially since this container has a single /tmp.
    wait_client() {
        for i in $(seq 1 30); do
            if [ "$(grep -ac "Unix slave $1 connected" /tmp/mmd.log)" -gt "$before" ]; then return; fi
            kill -0 "$wrapper" || break
            sleep 1
        done
        cat /tmp/mmd.log >&2
        [ ! -f /tmp/java.log ] || cat /tmp/java.log >&2
        exit 1
    }
    # Separate the daemon connection from the preceding protocol test.
    before=$(grep -ac "Unix slave mmd_bidcos connected" /tmp/mmd.log)
    ./run-rfd.sh &
    wrapper=$!
    wait_client mmd_bidcos
    grep -qx "Name = test-gateway" /var/etc/rfd.conf
    grep -qx "ComPortFile = /tmp/radio/mmd_bidcos" /var/etc/rfd.conf
    grep -qx "ComPortFile = /dev/mmd_bidcos" /etc/config/rfd.conf
    test -f /etc/config/keys
    test -f /etc/config/ids
    kill "$wrapper"
    wait "$wrapper"
    test ! -L /tmp/radio/mmd_bidcos
    before=0
    ./run-hmipserver.sh >/tmp/java.log 2>&1 &
    wrapper=$!
    wait_client mmd_hmip
    kill "$(cat /tmp/radio/helper.pid)"
    if wait "$wrapper"; then exit 1; fi
    test ! -L /tmp/radio/mmd_hmip
    kill "$mmd"
    wait "$mmd" || true
' <"$(dirname "$0")/uds-multimacd.pl"
