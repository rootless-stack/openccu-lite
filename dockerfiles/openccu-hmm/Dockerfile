FROM --platform=$BUILDPLATFORM docker.io/library/debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS package
ARG TARGETARCH
ARG TARGETVARIANT
ARG HMM_VERSION=4.0.1
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl && \
    rm -rf /var/lib/apt/lists/* && install -d -o 1000 -g 1000 /work /out
USER 1000:1000
WORKDIR /work
RUN set -eu; \
    case "$TARGETARCH/$TARGETVARIANT" in \
      amd64/) arch=x86_64; sha=3778f1f0fe301e74597c70efcc5cf33db1223590135422f4c294097f3d98f442 ;; \
      arm64/|arm64/v8) arch=aarch64; sha=78a29ae0e7819c4e5188d67c349881fef1b7f4e24a39665f5531ad9f7ec97eb2 ;; \
      arm/v7) arch=armv7l; sha=f3552305bfade126b22e843de7d48f47a4a74cd56b83c97320a23198f751540a ;; \
      *) echo "Unsupported Homematic Manager architecture: $TARGETARCH/$TARGETVARIANT" >&2; exit 1 ;; \
    esac; \
    url="https://github.com/hobbyquaker/homematic-manager/releases/download/v${HMM_VERSION}/hmm-ccu-${arch}-${HMM_VERSION}.tar.gz"; \
    curl -fsSL --retry 3 "$url" -o hmm.tar.gz; \
    printf '%s  hmm.tar.gz\n' "$sha" | sha256sum -c -; \
    tar -xzf hmm.tar.gz --no-same-owner --no-same-permissions; \
    install -d /out/opt/hmm/bin /out/usr/share/licenses/hmm; \
    install -m755 hmm/bin/node /out/opt/hmm/bin/node; \
    cp -R hmm/app /out/opt/hmm/; \
    cp hmm/www/icon.png /out/opt/hmm/; \
    cp hmm/LICENSE.node hmm/app/LICENSE hmm/app/node_modules/homematic-device-config/NOTICE.md /out/usr/share/licenses/hmm/; \
    printf '%s\n%s\n' "$url" "https://github.com/hobbyquaker/homematic-manager/tree/v${HMM_VERSION}" > /out/usr/share/licenses/hmm/SOURCE.txt; \
    test -f /out/opt/hmm/app/dist/cli.js

FROM docker.io/library/debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libatomic1 libstdc++6 && \
    rm -rf /var/lib/apt/lists/* && install -d -o 1000 -g 1000 /data
COPY --from=package /out/ /
COPY dockerfiles/openccu-hmm/*.mjs /opt/hmm/
USER 1000:1000
ENV HOME=/data
ENTRYPOINT ["/opt/hmm/bin/node", "/opt/hmm/launch.mjs"]
