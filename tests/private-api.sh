#!/bin/sh
# Exercise the published endpoint with a real API, without a radio or host data.
set -eu
project="private-api-$$"
compose() { docker compose -p "$project" -f docker-compose.yml "$@"; }
export OPENCCU_HTTP_BIND=127.0.0.1:
api=
cleanup() {
    if [ -n "$api" ]; then docker rm -f "$api"; fi
    compose down
}
trap cleanup EXIT
compose up -d lan
proxy=$(compose ps -q lan)
endpoint="http://$(compose port lan 8080)"
api=$(docker run -d --network "container:$proxy" --read-only --cap-drop=ALL \
    --security-opt no-new-privileges --user 1000:1000 \
    --tmpfs /usr/local:mode=1777 --tmpfs /run/occulite:mode=1777 \
    --tmpfs /var:mode=1777 --tmpfs /tmp:mode=1777 \
    "${1:-ghcr.io/rootless-stack/openccu-lite:3}" sh -ec '
    mkdir -p /usr/local/etc/config/crRFD
    echo occulite.hmip.adapter=none >/usr/local/etc/config/crRFD/hmip_user.conf
    echo "# occulite.bidcos.module=none" >/usr/local/etc/config/rfd.conf
    /usr/libexec/openccu-lite/run-radio-init.sh
    exec /usr/libexec/openccu-lite/run-occulited.sh')
check_api() {
    curl -fsS --retry 10 --retry-connrefused --retry-delay 1 -m 5 "$endpoint/api/meta/v1/version" |
        grep -q capabilities || { docker logs "$api"; exit 1; }
    # HMIPServer checks sessions directly on loopback. The web port must
    # never turn a remote request into a loopback session check.
    test "$(curl -sS -o /dev/null -w '%{http_code}' -m 5 -H 'Content-Type: application/json' \
        -d '{"method":"Event.poll","params":{"_session_id_":"invalid"}}' \
        "$endpoint/api/homematic.cgi")" = 404
}
check_api
docker restart -t 3 "$api"
check_api
