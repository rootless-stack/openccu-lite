#!/bin/sh
# A fresh OpenCCU instance with no physical radio. Both images must be local.
set -eu
core_image=${1:?Pass the patched OpenCCU image}
manager_image=${2:?Pass the Homematic Manager image}
core="hmm-core-$$"
manager="hmm-test-$$"
credentials="hmm-credentials-$$"
data="hmm-data-$$"
holder="hmm-data-holder-$$"
cleanup() {
    docker rm -f "$manager" "$core" "$holder" >/dev/null 2>&1 || true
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
# Keep the disposable tmpfs mounted while the boot restore task runs.
docker run -d --name "$holder" --network none --read-only --cap-drop=ALL \
    --security-opt no-new-privileges --user 1000:1000 \
    -v "$data:/usr/local" --entrypoint sleep "$core_image" infinity >/dev/null
docker run -d --name "$core" --network none --read-only --cap-drop=ALL \
    --security-opt no-new-privileges --user 1000:1000 \
    -v "$data:/usr/local" --tmpfs /run/occulite:mode=1777 \
    --tmpfs /var:mode=1777 --tmpfs /tmp:mode=1777 \
    -v "$credentials:/run/occulite/addon-tokens" -e OPENCCU_HMM=1 -e OPENCCU_PRIVATE_NETWORK=1 \
    "$@" "$core_image" /usr/libexec/openccu-lite/run-occulited.sh >/dev/null
request() { docker exec "$core" curl -sS -m 5 "$@"; }
url=http://127.0.0.1:8183
for _ in $(seq 1 30); do
    if request -f "$url/api/meta/v1/version" >/dev/null 2>&1; then break; fi
    sleep 1
done
request -f "$url/api/meta/v1/version" >/dev/null || { docker logs "$core"; exit 1; }
test "$(request -o /dev/null -w '%{http_code}' "$url/addons/hmm/")" = 401
docker exec "$core" mkdir -m 0700 /usr/local/hmm
docker run -d --name "$manager" --network "container:$core" --read-only \
    --cap-drop=ALL --security-opt no-new-privileges --user 1000:1000 \
    --mount "type=volume,source=$data,target=/data,volume-subpath=hmm" --tmpfs /tmp:mode=1777 \
    -v "$credentials:/run/occulite/addon-tokens:ro" "$manager_image" >/dev/null
for _ in $(seq 1 20); do
    if docker exec "$manager" /bin/sh /opt/hmm/run.sh --healthcheck; then break; fi
    sleep 1
done
docker exec "$manager" /bin/sh /opt/hmm/run.sh --healthcheck || { docker logs "$manager"; exit 1; }
# The account and cookie file are isolated in the temporary test instance.
request -f -c /tmp/hmm-cookie -H 'Content-Type: application/json' \
    -d '{"username":"testadmin","password":"Integration-Test-Only-42!"}' "$url/api/auth/v1/setup" >/dev/null
request -fb /tmp/hmm-cookie "$url/api/auth/v1/state" |
    jq -e '.disabled_features | contains(["lan-discovery", "power", "addon-management", "firewall"])' >/dev/null
# Firewall startup would create this file even when loading the rules fails.
docker exec "$core" test ! -e /etc/config/firewall-rules.json
request -fb /tmp/hmm-cookie "$url/api/system/v1/storage" |
    jq -e '.kernel_log == false and .health_source == "host"' >/dev/null
if docker logs "$core" 2>&1 | grep -q 'storage: the kernel log could not be read'; then
    echo "Storage monitoring attempted to read the host kernel log" >&2
    exit 1
fi
test "$(request -b /tmp/hmm-cookie -H 'X-Occulite-Request: 1' -X POST -o /dev/null -w '%{http_code}' \
    "$url/api/system/v1/radio/lan-devices/search")" = 501
request -fb /tmp/hmm-cookie "$url/api/system/v1/addons" |
    jq -e 'any(.addons[]; .id == "hmm" and .enabled and .running)' >/dev/null
request -fb /tmp/hmm-cookie "$url/api/system/v1/nav" | grep -q '/addons/hmm/'
request -fb /tmp/hmm-cookie "$url/addons/hmm/" | grep -iq 'homematic'
test "$(request -b /tmp/hmm-cookie -H 'X-Occulite-Request: 1' -X POST -o /dev/null -w '%{http_code}' "$url/api/system/v1/reboot")" = 501
request -fb /tmp/hmm-cookie -H 'X-Occulite-Request: 1' -X POST "$url/api/auth/v1/logout" >/dev/null
test "$(request -b /tmp/hmm-cookie -H 'X-Occulite-Session: untrusted' -o /dev/null -w '%{http_code}' "$url/addons/hmm/")" = 401

# Exercise a real .sbk round trip using the Manager's profile subtree.
docker rm -f "$manager" >/dev/null
docker exec "$core" test -s /usr/local/hmm/config.json
request -fb /tmp/hmm-cookie -H 'X-Occulite-Request: 1' \
    -d '{"username":"testadmin","password":"Integration-Test-Only-42!"}' \
    -H 'Content-Type: application/json' -c /tmp/hmm-cookie "$url/api/auth/v1/login" >/dev/null
request -fb /tmp/hmm-cookie -o /tmp/snapshot.sbk "$url/api/system/v1/backup"
docker exec "$core" sh -ec '
    tar -xf /tmp/snapshot.sbk -O usr_local.tar.gz | tar -tzf - >/tmp/backup-files
    grep -qx usr/local/hmm/config.json /tmp/backup-files
    ! grep -Eq "(addon-tokens|hmm\.api)" /tmp/backup-files
    sha256sum /usr/local/hmm/config.json >/usr/local/tmp/profile.sha256
    printf "changed" >/usr/local/hmm/config.json'
restore=$(request -fb /tmp/hmm-cookie -H 'X-Occulite-Request: 1' \
    -H 'Content-Type: application/octet-stream' --data-binary @/tmp/snapshot.sbk "$url/api/system/v1/restore/check")
file=$(printf '%s' "$restore" | jq -er '.file | select(test("^restore-[a-zA-Z0-9._-]+[.]sbk$"))')
request --fail-with-body -b /tmp/hmm-cookie -H 'X-Occulite-Request: 1' -H 'Content-Type: application/json' \
    -d "{\"file\":\"$file\",\"confirm\":true}" "$url/api/system/v1/restore/apply" | jq -e '.ok == true' >/dev/null
docker stop "$core" >/dev/null
docker run --rm --network none --read-only --cap-drop=ALL \
    --security-opt no-new-privileges --user 1000:1000 \
    -v "$data:/usr/local" --tmpfs /run/occulite:mode=1777 \
    --tmpfs /var:mode=1777 --tmpfs /tmp:mode=1777 "$@" "$core_image" sh -ec '
    test -e /usr/local/.doBackupRestore
    /usr/libexec/openccu-lite/run-radio-init.sh
    sha256sum -c /usr/local/tmp/profile.sha256'
