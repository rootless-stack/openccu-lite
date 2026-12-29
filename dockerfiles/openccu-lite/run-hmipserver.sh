#!/bin/sh
# run-hmipserver.sh — HmIP-RF, HmIP-Wired (HmIPW-DRAP), HmIP-HAP, and
# VirtualDevices server. Runs HMIPServer.jar when an HmIP radio is planned,
# or HMServer.jar (VirtualDevices only) when HmIP-RF is set to none.
#
# Optional experimental driverless mode: set BMCOND_ARGS (e.g. "-E 192.0.2.50 --start-app"
# for HB-RF-ETH or "-U 1b1f:c020" for HmIP-RFUSB) to run bmcond in-container
# with a private PTY instead of host DKMS kernel modules.
set -eu

BMCOND_ARGS="${BMCOND_ARGS:-}"
MULTIMACD_UDS="${MULTIMACD_UDS:-}"

if [ -z "${BMCOND_ARGS}" ] && [ -z "${MULTIMACD_UDS}" ] && [ ! -e /run/occulite/radio/hmipserver.enabled ]; then
  echo "openccu-hmipserver: disabled by radio plan"
  exit 0
fi

if [ -z "${BMCOND_ARGS}" ] && [ -z "${MULTIMACD_UDS}" ] && [ -e /run/occulite/radio/hmipserver.fatal ]; then
  echo "openccu-hmipserver: halted by fatal radio marker (/run/occulite/radio/hmipserver.fatal)" >&2
  cat /run/occulite/radio/hmipserver.fatal >&2 || true
  exit 0
fi

mkdir -p /var/lock /run/lock /tmp/measurement /var/hmipserver /var/hmipserver/diagrams-off \
  /usr/local/etc/config/crRFD/data /usr/local/etc/config/eshlight

# Clear stale RXTX serial lockfiles from previous container runs.
# /var is a shared host tmpfs; because Java runs as PID 1 inside the container,
# a leftover /var/lock/LCK..mmd_hmip containing PID 1 makes libNRJavaSerial
# think the port is held by a live process and fail with NoSuchPortException.
rm -f /var/lock/LCK..* /run/lock/LCK..*

HMIP_JAVA_OPTS=""
HMIP_CLASSPATH="/opt/HMServer/HMIPServer.jar:/opt/HMServer/coupling/ESHBridge.jar"
HMIP_CLASS="de.eq3.ccu.server.ip.HMIPServer"
HMIP_ARGS="/var/etc/crRFD.conf /var/etc/HMServer.conf"

HELPER_PID=""
if [ -n "${BMCOND_ARGS}" ] || [ -n "${MULTIMACD_UDS}" ]; then
  if [ -n "${BMCOND_ARGS}" ]; then
    RADIO_PTY="/tmp/bmcond-uart"
    rm -f "${RADIO_PTY}"
    # Restrict bmcond's unauthenticated admin/flash API (:9126) strictly to loopback.
    export BMCOND_API_BIND="${BMCOND_API_BIND:-127.0.0.1}"
    # shellcheck disable=SC2086
    /usr/bin/busmatic-concentrator ${BMCOND_ARGS} --raw-uart="${RADIO_PTY}" &
    HELPER_PID=$!
  else
    RADIO_PTY="/tmp/mmd_hmip"
    rm -f "${RADIO_PTY}"
    /usr/bin/uds-pty-bridge /var/run/mmd/mmd_hmip.sock "${RADIO_PTY}" &
    HELPER_PID=$!
  fi
  # shellcheck disable=SC2329
  cleanup_helper() {
    kill "${HELPER_PID}" 2>/dev/null || true
    wait "${HELPER_PID}" 2>/dev/null || true
  }
  trap cleanup_helper EXIT TERM INT

  i=0
  while [ "$i" -lt 30 ]; do
    [ -c "${RADIO_PTY}" ] && break
    if ! kill -0 "${HELPER_PID}" 2>/dev/null; then
      echo "ERROR: radio helper exited before creating ${RADIO_PTY}" >&2
      exit 1
    fi
    i=$((i + 1))
    sleep 1
  done
  if [ ! -c "${RADIO_PTY}" ]; then
    echo "ERROR: timed out waiting for ${RADIO_PTY}" >&2
    exit 1
  fi

  cp /etc/config_templates/log4j2.xml /var/etc/log4j2.xml
  cp /etc/HMServer.conf /var/etc/HMServer.conf
  sed "s|^Adapter\.1\.Port=/dev/.*$|Adapter.1.Port=${RADIO_PTY}|" \
    /etc/config_templates/crRFD.conf >/var/etc/crRFD.conf
  sed -i "/^Legacy\.BindAddress=/d" /var/etc/crRFD.conf
  echo "Legacy.BindAddress=127.0.0.1" >>/var/etc/crRFD.conf

  # occulited radio run removes HmIP-RF and flags missing_hmip when no host
  # kernel radio module is present; restore the entry and clear the false
  # missing-module warning once the userspace radio PTY is up.
  IFACES="/usr/local/etc/config/InterfacesList.xml"
  if [ -f "${IFACES}" ] && ! grep -q '<name>HmIP-RF<' "${IFACES}"; then
    sed -i 's|</interfaces>|<ipc><name>HmIP-RF</name><url>xmlrpc://127.0.0.1:32010</url><info>HmIP-RF</info></ipc>\n&|' "${IFACES}"
  fi
  PLAN="/run/occulite/radio/plan.json"
  if [ -w "${PLAN}" ] && grep -q '"missing_hmip":' "${PLAN}"; then
    sed -i '/"missing_hmip":/d' "${PLAN}"
  fi

  ARCH="$(uname -m)"
  HMIP_JAVA_OPTS="-Dos.arch=${ARCH} -Dgnu.io.rxtx.SerialPorts=${RADIO_PTY} -Xmx${HMIP_MAXHEAP_MB:-384}m -Dio.netty.tryReflectionSetAccessible=true --add-opens java.base/java.lang=ALL-UNNAMED --add-opens java.base/java.util=ALL-UNNAMED --add-opens java.base/java.nio=ALL-UNNAMED --add-opens java.base/sun.nio.ch=ALL-UNNAMED --add-opens java.base/jdk.internal.misc=ALL-UNNAMED --add-exports java.base/sun.nio.ch=ALL-UNNAMED --add-exports java.base/jdk.internal.misc=ALL-UNNAMED"
else
  /usr/bin/occulited radio prep hmipserver

  if [ -r /run/occulite/radio/hmipserver.env ]; then
    while IFS='=' read -r k v; do
      case "$k" in
        HMIP_JAVA_OPTS) HMIP_JAVA_OPTS="$v" ;;
        HMIP_CLASSPATH) HMIP_CLASSPATH="$v" ;;
        HMIP_CLASS)     HMIP_CLASS="$v" ;;
        HMIP_ARGS)      HMIP_ARGS="$v" ;;
      esac
    done </run/occulite/radio/hmipserver.env
  fi
fi

# Enforce loopback-only bind on 39292 and redirect 127.0.0.1:80 -> 127.0.0.1:8183
# so heating-group /api/homematic.cgi session checks reach occulited directly.
export LD_PRELOAD=/usr/lib/openccu-lite/libbindlo.so
export BINDLO_PORTS=39292
export BINDLO_CONNECT_REDIRECT=80:8183

if [ -n "${HELPER_PID}" ]; then
  # Keep shell as supervisor so trap stops bmcond/uds-pty-bridge cleanly on
  # container stop and container exits if either helper or java terminates.
  # shellcheck disable=SC2086
  java \
    ${HMIP_JAVA_OPTS} \
    -DlibNRJavaSerialv8.userlib=/usr/lib/openccu-lite/libNRJavaSerial.so \
    -DlibNRJavaSerialv7_HF.userlib=/usr/lib/openccu-lite/libNRJavaSerial.so \
    -DlibNRJavaSerial.userlib=/usr/lib/openccu-lite/libNRJavaSerial.so \
    -Dlog4j.configurationFile=file:///var/etc/log4j2.xml \
    -Dfile.encoding=ISO-8859-1 \
    -cp "${HMIP_CLASSPATH}" \
    "${HMIP_CLASS}" \
    ${HMIP_ARGS} &
  JAVA_PID=$!
  while kill -0 "${JAVA_PID}" 2>/dev/null && kill -0 "${HELPER_PID}" 2>/dev/null; do
    sleep 2 &
    wait $! || true
  done
  kill "${JAVA_PID}" "${HELPER_PID}" 2>/dev/null || true
  wait "${JAVA_PID}" 2>/dev/null || true
  exit 1
fi

# shellcheck disable=SC2086
exec java \
  ${HMIP_JAVA_OPTS} \
  -DlibNRJavaSerialv8.userlib=/usr/lib/openccu-lite/libNRJavaSerial.so \
  -DlibNRJavaSerialv7_HF.userlib=/usr/lib/openccu-lite/libNRJavaSerial.so \
  -DlibNRJavaSerial.userlib=/usr/lib/openccu-lite/libNRJavaSerial.so \
  -Dlog4j.configurationFile=file:///var/etc/log4j2.xml \
  -Dfile.encoding=ISO-8859-1 \
  -cp "${HMIP_CLASSPATH}" \
  "${HMIP_CLASS}" \
  ${HMIP_ARGS}
