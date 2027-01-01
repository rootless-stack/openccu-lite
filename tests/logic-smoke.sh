#!/bin/sh
# Exercise the real Logic image with a patched core and disposable state.
set -eu
core_image=${1:?Pass the patched OpenCCU image}
logic_image=${2:?Pass the Logic image}
core="logic-core-$$"
logic="logic-test-$$"
credentials="logic-credentials-$$"
data="logic-data-$$"
cleanup() {
    docker rm -f "$logic" "$core" >/dev/null 2>&1 || true
    docker volume rm "$credentials" "$data" >/dev/null 2>&1 || true
}
trap cleanup EXIT
set --
if [ -n "${OCCULITED_TEST_BINARY:-}" ]; then
    set -- -v "$OCCULITED_TEST_BINARY:/usr/bin/occulited:ro"
fi
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs \
    --opt o=uid=1000,gid=1000,mode=0700,noexec,nodev,nosuid "$credentials" >/dev/null
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs \
    --opt o=uid=1000,gid=1000,mode=0700,noexec,nodev,nosuid "$data" >/dev/null
docker run -d --name "$core" --network none --read-only --cap-drop=ALL \
    --security-opt no-new-privileges --user 1000:1000 \
    --tmpfs /usr/local:mode=1777 --tmpfs /run/occulite:mode=1777 \
    --tmpfs /var:mode=1777 --tmpfs /tmp:mode=1777 \
    -v "$credentials:/run/occulite/logic-credentials" -v "$data:/tmp/logic-test-hold" -e OPENCCU_LOGIC=1 \
    "$@" "$core_image" sh -ec '
        mkdir -p /usr/local/etc/config/crRFD
        echo occulite.hmip.adapter=none >/usr/local/etc/config/crRFD/hmip_user.conf
        echo "# occulite.bidcos.module=none" >/usr/local/etc/config/rfd.conf
        /usr/libexec/openccu-lite/run-radio-init.sh
        exec /usr/libexec/openccu-lite/run-occulited.sh' >/dev/null
request() { docker exec "$core" curl -sS -m 5 "$@"; }
url=http://127.0.0.1:8183
for _ in $(seq 1 30); do
    if request -f "$url/api/meta/v1/version" >/dev/null 2>&1; then break; fi
    sleep 1
done
request -f "$url/api/meta/v1/version" >/dev/null || { docker logs "$core"; exit 1; }
test "$(request -H 'X-Occulite-Session: untrusted' -o /dev/null -w '%{http_code}' "$url/addons/logic/")" = 401
docker run -d --name "$logic" --network "container:$core" --read-only \
    --cap-drop=ALL --security-opt no-new-privileges --user 1000:1000 \
    -v "$data:/var/lib/logic" --tmpfs /tmp:mode=1777 \
    -v "$credentials:/run/occulite/logic-credentials:ro" "$logic_image" \
    -www /app/www -addon-dir /var/lib/logic -conf-dir /var/lib/logic/config \
    -system "$url" -web "$url" -token-file /run/occulite/logic-credentials/logic.api >/dev/null
request -f -c /tmp/logic-cookie -H 'Content-Type: application/json' \
    -d '{"username":"testadmin","password":"Integration-Test-Only-42!"}' "$url/api/auth/v1/setup" >/dev/null
request -fb /tmp/logic-cookie "$url/api/auth/v1/state" |
    jq -e '.disabled_features | contains(["power", "addon-management"]) and (index("lan-discovery") == null)' >/dev/null
request -fb /tmp/logic-cookie "$url/api/system/v1/log" | jq -e '.source == "files"' >/dev/null
api="$url/addons/logic/api/v1"
for _ in $(seq 1 20); do
    if request -fb /tmp/logic-cookie "$api/health" >/dev/null 2>&1; then break; fi
    sleep 1
done
request -fb /tmp/logic-cookie "$api/health" | grep -q '"ok":true' || { docker logs "$core"; docker logs "$logic"; exit 1; }
request -fb /tmp/logic-cookie "$url/api/system/v1/addons" |
    jq -e 'any(.addons[]; .id == "logic" and .enabled and .running)' >/dev/null
request -fb /tmp/logic-cookie "$url/api/system/v1/nav" | grep -q '/addons/logic/'
request -fb /tmp/logic-cookie -H 'X-Occulite-Request: 1' "$url/api/rpc/v1/interfaces" | grep -q '"name":"Logic"'
request -fb /tmp/logic-cookie "$url/addons/logic/" | grep -iq '<html'
request -fb /tmp/logic-cookie -H 'X-CCU-Addon-Request: 1' -H 'X-Occulite-Request: 1' -H 'Content-Type: application/json' \
    -d '{"variable":{"name":"Container smoke","type":"bool","visible":true},"value":true}' \
    "$api/variables" | grep -q '"key":"container-smoke"'
# Stream the synthetic fixture so Docker never has to write into the read-only container rootfs.
preview=$(docker exec -i "$core" curl -fsS -m 5 -b /tmp/logic-cookie \
    -H 'X-CCU-Addon-Request: 1' -H 'X-Occulite-Request: 1' \
    -H 'Content-Type: application/octet-stream' --data-binary @- \
    "$api/import/preview?all_inactive=1" < vendor/lite-addon-logic/internal/regadom/testdata/fixture.regadom)
id=$(printf '%s' "$preview" | jq -er '.id | select(test("^[a-f0-9]{16}$"))')
request -fb /tmp/logic-cookie -H 'X-CCU-Addon-Request: 1' -H 'X-Occulite-Request: 1' -X POST \
    "$api/import/$id/apply" | jq -e '.result.programs > 0 and .result.variables > 0' >/dev/null
docker stop "$logic" >/dev/null
request -fb /tmp/logic-cookie "$url/api/system/v1/addons" |
    grep -q '"id":"logic"[^}]*"running":false'
request -f "$url/api/meta/v1/version" >/dev/null

docker start "$logic" >/dev/null
for _ in $(seq 1 20); do
    if request -fb /tmp/logic-cookie "$api/health" >/dev/null 2>&1; then break; fi
    sleep 1
done
request -fb /tmp/logic-cookie "$api/overview" |
    jq -e '(.programs | length > 0) and any(.variables[]; .def.key == "container-smoke" and .value == true)' >/dev/null
