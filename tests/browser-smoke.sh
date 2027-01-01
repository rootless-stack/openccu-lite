#!/bin/sh
# Exercise the compiled UI through Caddy over HTTPS in a disposable stack.
set -eu
core_image=${1:?Pass the patched OpenCCU image}
manager_image=${2:?Pass the Homematic Manager image}
core="browser-core-$$"
manager="browser-manager-$$"
proxy="browser-proxy-$$"
credentials="browser-credentials-$$"
fixture=$(mktemp -d)
cleanup() {
    docker rm -f "$manager" "$proxy" "$core" >/dev/null 2>&1 || true
    docker volume rm "$credentials" >/dev/null 2>&1 || true
    rm -rf "$fixture"
}
trap cleanup EXIT
set --
if [ -n "${OCCULITED_TEST_BINARY:-}" ]; then
    set -- -v "$OCCULITED_TEST_BINARY:/usr/bin/occulited:ro"
fi
sed 's/auto_https off/auto_https disable_redirects\n\tskip_install_trust/' quadlet/lan/caddy/Caddyfile > "$fixture/Caddyfile"
cat >> "$fixture/Caddyfile" <<'CADDY'

https://localhost:8443 {
    tls internal
    reverse_proxy 127.0.0.1:8080
}
CADDY
chmod 0755 "$fixture"
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs \
    --opt o=uid=1000,gid=1000,mode=0700,noexec,nodev,nosuid "$credentials" >/dev/null
docker run -d --name "$core" --publish 127.0.0.1::8443 --read-only --cap-drop=ALL \
    --security-opt no-new-privileges --user 1000:1000 \
    --tmpfs /usr/local:mode=1777 --tmpfs /run/occulite:mode=1777 \
    --tmpfs /var:mode=1777 --tmpfs /tmp:mode=1777 \
    -v "$credentials:/run/occulite/addon-tokens" -e OPENCCU_HMM=1 \
    "$@" "$core_image" /usr/libexec/openccu-lite/run-occulited.sh >/dev/null
caddy_image=$(sed -n 's/^Image=//p' quadlet/lan/openccu-relay.container.example)
docker run -d --name "$proxy" --network "container:$core" --read-only --cap-drop=ALL \
    --security-opt no-new-privileges --user 1000:1000 \
    --tmpfs /data:mode=0700,uid=1000,gid=1000 --tmpfs /config:mode=0700,uid=1000,gid=1000 \
    -v "$fixture:/etc/caddy:ro" "$caddy_image" >/dev/null
docker run -d --name "$manager" --network "container:$core" --read-only \
    --cap-drop=ALL --security-opt no-new-privileges --user 1000:1000 \
    --tmpfs /data:mode=0700,uid=1000,gid=1000 --tmpfs /tmp:mode=1777 \
    -v "$credentials:/run/occulite/addon-tokens:ro" "$manager_image" >/dev/null
published=$(docker port "$core" 8443)
origin="https://localhost:${published##*:}"
for _ in $(seq 1 30); do
    if curl -kfsS "$origin/api/meta/v1/version" >/dev/null 2>&1; then break; fi
    sleep 1
done
curl -kfsS "$origin/api/meta/v1/version" >/dev/null || { docker logs "$proxy"; docker logs "$core"; exit 1; }
node tests/container-browser.mjs "$origin"
