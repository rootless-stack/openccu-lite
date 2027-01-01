#!/bin/sh
# A fresh OpenCCU instance with no physical radio. Both images must be local.
set -eu
core_image=${1:?Pass the patched OpenCCU image}
manager_image=${2:?Pass the Homematic Manager image}
core="hmm-core-$$"
manager="hmm-test-$$"
credentials="hmm-credentials-$$"
cleanup() {
    docker rm -f "$manager" "$core" >/dev/null 2>&1 || true
    docker volume rm "$credentials" >/dev/null 2>&1 || true
}
trap cleanup EXIT
set --
if [ -n "${OCCULITED_TEST_BINARY:-}" ]; then
    set -- -v "$OCCULITED_TEST_BINARY:/usr/bin/occulited:ro"
fi
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs \
    --opt o=uid=1000,gid=1000,mode=0700,noexec,nodev,nosuid "$credentials" >/dev/null
docker run -d --name "$core" --network none --read-only --cap-drop=ALL \
    --security-opt no-new-privileges --user 1000:1000 \
    --tmpfs /usr/local:mode=1777 --tmpfs /run/occulite:mode=1777 \
    --tmpfs /var:mode=1777 --tmpfs /tmp:mode=1777 \
    -v "$credentials:/run/occulite/addon-tokens" -e OPENCCU_HMM=1 \
    "$@" "$core_image" /usr/libexec/openccu-lite/run-occulited.sh >/dev/null
request() { docker exec "$core" curl -sS -m 5 "$@"; }
url=http://127.0.0.1:8183
for _ in $(seq 1 30); do
    if request -f "$url/api/meta/v1/version" >/dev/null 2>&1; then break; fi
    sleep 1
done
request -f "$url/api/meta/v1/version" >/dev/null || { docker logs "$core"; exit 1; }
test "$(request -o /dev/null -w '%{http_code}' "$url/addons/hmm/")" = 401
docker run -d --name "$manager" --network "container:$core" --read-only \
    --cap-drop=ALL --security-opt no-new-privileges --user 1000:1000 \
    --tmpfs /data:mode=0700,uid=1000,gid=1000 --tmpfs /tmp:mode=1777 \
    -v "$credentials:/run/occulite/addon-tokens:ro" "$manager_image" >/dev/null
for _ in $(seq 1 20); do
    if docker exec "$manager" /opt/hmm/bin/node /opt/hmm/healthcheck.mjs; then break; fi
    sleep 1
done
docker exec "$manager" /opt/hmm/bin/node /opt/hmm/healthcheck.mjs || { docker logs "$manager"; exit 1; }
# The account and cookie file are isolated in the temporary test instance.
request -f -c /tmp/hmm-cookie -H 'Content-Type: application/json' \
    -d '{"username":"testadmin","password":"Integration-Test-Only-42!"}' "$url/api/auth/v1/setup" >/dev/null
request -fb /tmp/hmm-cookie "$url/api/system/v1/addons" | grep -q '"id":"hmm"'
request -fb /tmp/hmm-cookie "$url/api/system/v1/nav" | grep -q '/addons/hmm/'
request -fb /tmp/hmm-cookie "$url/addons/hmm/" | grep -iq 'homematic'
test "$(request -b /tmp/hmm-cookie -H 'X-Occulite-Request: 1' -X POST -o /dev/null -w '%{http_code}' "$url/api/system/v1/reboot")" = 501
request -fb /tmp/hmm-cookie -H 'X-Occulite-Request: 1' -X POST "$url/api/auth/v1/logout" >/dev/null
test "$(request -b /tmp/hmm-cookie -H 'X-Occulite-Session: untrusted' -o /dev/null -w '%{http_code}' "$url/addons/hmm/")" = 401
