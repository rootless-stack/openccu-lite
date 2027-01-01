#!/bin/sh
# Exercise real Docker tmpfs mounts without hardware, host networking or user data.
set -eu
project="radio-test-$$"
fixtures=$(mktemp -d)
chmod 755 "$fixtures"
config=$fixtures/compose.json
compose() { docker compose -p "$project" -f "$config" "$@"; }
# shellcheck disable=SC2329
cleanup() {
    compose down -v
    rm -rf "$fixtures"
}
# Use the runtime base in CI. A local OpenCCU image can also be supplied.
export OPENCCU_IMAGE="${1:-$(awk '/^FROM / { image=$2 } END { print image }' dockerfiles/openccu-lite/Dockerfile)}"
cp dockerfiles/openccu-lite/*.sh "$fixtures/"
if [ "$#" = 0 ]; then
    cat >"$fixtures/run-radio-init.sh" <<'INIT'
#!/bin/sh
set -eu
mkdir -p /run/occulite/radio
echo '{}' >/run/occulite/radio/plan.json
echo ready >/var/hm_mode
INIT
fi
cat >"$fixtures/run-occulited.sh" <<'API'
#!/bin/sh
set -eu
test -s /var/hm_mode
test -s /run/occulite/radio/plan.json
touch /tmp/started
exec sleep infinity
API
export OPENCCU_UID=1000 OPENCCU_GID=1000
docker compose -p "$project" -f docker-compose.yml config --format json |
    jq -e --arg dir "$fixtures" '
        if all(.services[]; .restart == "unless-stopped") then . else error("restart policy") end |
        .services |= with_entries(select(.key == "radio-init" or .key == "rfd" or .key == "occulited")) |
        .services[] |= (
            del(.devices,.container_name,.depends_on.multimacd,.depends_on.lan) |
            .network_mode = "none" |
            .volumes |= map(select(.type == "volume")) |
            .volumes += [($dir + ":/usr/libexec/openccu-lite:ro")] |
            .healthcheck.interval = "1s"
        ) |
        .services["radio-init"].tmpfs += ["/usr/local:mode=1777"] |
        .services.occulited.healthcheck.test = ["CMD","test","-e","/tmp/started"]
    ' >"$config"
trap cleanup EXIT
compose up -d --wait --wait-timeout 45
compose stop -t 2
# Bypass Compose dependency ordering just as Engine does at boot.
docker start "$(compose ps -aq rfd)" "$(compose ps -aq occulited)"
sleep 2
compose exec -T rfd sh -ec 'test ! -e /tmp/disabled && test ! -e /run/occulite/compose-ready'
compose exec -T occulited test ! -e /tmp/started
docker start "$(compose ps -aq radio-init)"
for _ in $(seq 1 30); do
    if compose exec -T occulited test -e /tmp/started && compose exec -T rfd test -e /tmp/disabled; then
        for id in $(compose ps -q); do
            test "$(docker inspect -f '{{.RestartCount}}' "$id")" = 0
        done
        exit 0
    fi
    sleep 1
done
compose logs
exit 1
