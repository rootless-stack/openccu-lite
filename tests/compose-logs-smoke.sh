#!/bin/sh
# Exercise Docker's real logging driver without hardware or host data.
set -eu
export OPENCCU_IMAGE="${1:?Pass the local OpenCCU image}"
export OPENCCU_LOG_PORT="${OPENCCU_LOG_PORT:-34224}"
config=$(mktemp)
project="log-test-$$"
compose() { docker compose -p "$project" -f "$config" "$@"; }
cleanup() {
    compose down -v >/dev/null 2>&1 || true
    rm -f "$config"
}
trap cleanup EXIT
docker compose -p "$project" -f docker-compose.yml config --format json |
    jq '
        .services |= with_entries(select(.key == "log-collector" or .key == "occulited" or .key == "rfd")) |
        (.services.rfd, .services.occulited) |= (
            del(.container_name, .depends_on, .devices, .entrypoint, .healthcheck) |
            .network_mode = "none" |
            .volumes |= map(select(.source == "openccu-logs")) |
            .tmpfs = ["/usr/local:mode=1777","/run/occulite:mode=1777","/var:mode=1777","/tmp:mode=1777"]
        ) |
        .services.rfd.command = ["sh", "-c", "
            while :; do
                if test -f /tmp/restarted; then
                    echo radio-restarted >&2
                else
                    echo radio-ready >&2
                fi
                sleep 1
            done
        "]
    ' >"$config"
# Async forwarding can lose events while the collector is down. Keep emitting
# until delivery resumes, with a distinct marker for the second startup.
compose up -d rfd occulited
api() {
    compose exec -T occulited curl -fsS -m 5 -b /tmp/cookie "$@"
}
url=http://127.0.0.1:8183/api
for _ in $(seq 1 30); do
    if api "$url/meta/v1/version" >/dev/null 2>&1; then break; fi
    sleep 1
done
api -c /tmp/cookie -H 'Content-Type: application/json' \
    -d '{"username":"testadmin","password":"Integration-Test-Only-42!"}' "$url/auth/v1/setup" >/dev/null
compose up -d log-collector
wait_for_log() {
    for _ in $(seq 1 20); do
        if api "$url/system/v1/log?unit=openccu-rfd" |
            jq -e --arg marker "$1" '.source == "files" and any(.lines[]; .unit == "openccu-rfd" and .message == $marker)' >/dev/null; then
            return
        fi
        sleep 1
    done
    compose logs log-collector rfd
    api "$url/system/v1/log"
    exit 1
}
wait_for_log radio-ready
compose restart -t 1 log-collector
compose restart -t 1 rfd
compose exec -T rfd touch /tmp/restarted
wait_for_log radio-restarted
api "$url/system/v1/log/download?format=json&unit=openccu-rfd" | jq -se '
    all(.[]; .unit == "openccu-rfd") and
    any(.[]; .message == "radio-ready") and any(.[]; .message == "radio-restarted")
' >/dev/null
compose logs rfd | grep -q radio-ready
