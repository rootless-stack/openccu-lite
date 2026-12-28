#!/bin/sh
# run-hmipserver.sh — HmIP-RF, HmIP-Wired (HmIPW-DRAP), HmIP-HAP, and
# VirtualDevices server. Runs HMIPServer.jar when an HmIP radio is planned,
# or HMServer.jar (VirtualDevices only) when HmIP-RF is set to none.
set -eu

if [ ! -e /run/occulite/radio/hmipserver.enabled ]; then
  echo "openccu-hmipserver: disabled by radio plan"
  exit 0
fi

if [ -e /run/occulite/radio/hmipserver.fatal ]; then
  echo "openccu-hmipserver: halted by fatal radio marker (/run/occulite/radio/hmipserver.fatal)" >&2
  cat /run/occulite/radio/hmipserver.fatal >&2 || true
  exit 0
fi

mkdir -p /var/lock /run/lock /tmp/measurement /var/hmipserver /var/hmipserver/diagrams-off
/usr/bin/occulited radio prep hmipserver

HMIP_JAVA_OPTS=""
HMIP_CLASSPATH="/opt/HMServer/HMIPServer.jar:/opt/HMServer/coupling/ESHBridge.jar"
HMIP_CLASS="de.eq3.ccu.server.ip.HMIPServer"
HMIP_ARGS="/var/etc/crRFD.conf /var/etc/HMServer.conf"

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

# Enforce loopback-only bind on 39292 and redirect 127.0.0.1:80 -> 127.0.0.1:8183
# so heating-group /api/homematic.cgi session checks reach occulited directly.
export LD_PRELOAD=/usr/lib/openccu-lite/libbindlo.so
export BINDLO_PORTS=39292
export BINDLO_CONNECT_REDIRECT=80:8183

# shellcheck disable=SC2086
exec java \
  ${HMIP_JAVA_OPTS} \
  -DlibNRJavaSerialv8.userlib=/usr/lib/openccu-lite/libNRJavaSerial.so \
  -DlibNRJavaSerial.userlib=/usr/lib/openccu-lite/libNRJavaSerial.so \
  -Dlog4j.configurationFile=file:///var/etc/log4j2.xml \
  -Dfile.encoding=ISO-8859-1 \
  -cp "${HMIP_CLASSPATH}" \
  "${HMIP_CLASS}" \
  ${HMIP_ARGS}
