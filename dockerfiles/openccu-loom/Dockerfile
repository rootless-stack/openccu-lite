# Rootless multi-arch (linux/amd64, linux/arm64, linux/arm/v7) OpenCCU-Loom
# container image built from source (pure Go + embedded Svelte SPA) into
# distroless:nonroot.
#
# All third-party downloads and builds run as an unprivileged build user.

ARG LOOM_VERSION=0.126.0

# --- Stage 1: fetch source and build the Svelte SPA natively ---------------
FROM --platform=$BUILDPLATFORM docker.io/library/node:24-alpine@sha256:deb5d6677935319519001805859a80efb24b45a7e9e291f574809f3b938eba6f AS spa

ARG LOOM_VERSION

# hadolint ignore=DL3018
RUN addgroup -g 1001 build && \
    adduser -u 1001 -G build -H -D -s /sbin/nologin build && \
    apk add --no-cache git ca-certificates && \
    install -d -o build -g build /src /tmp/npm-cache

USER build
WORKDIR /src

RUN git clone --depth 1 --branch "v${LOOM_VERSION}" \
      https://github.com/SukramJ/openccu-loom.git /src

WORKDIR /src/assets/ui
RUN npm_config_cache=/tmp/npm-cache npm ci && \
    npm run build

# --- Stage 2: cross-compile pure-Go daemon with embedded SPA ----------------
FROM --platform=$BUILDPLATFORM docker.io/library/golang:1.27-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS builder

ARG TARGETOS
ARG TARGETARCH
ARG TARGETVARIANT
ARG LOOM_VERSION

# hadolint ignore=DL3018
RUN addgroup -g 1001 build && \
    adduser -u 1001 -G build -H -D -s /sbin/nologin build && \
    apk add --no-cache ca-certificates && \
    install -d -o build -g build /src /out

COPY --from=spa --chown=build:build /src /src

USER build
WORKDIR /src

RUN set -eu; \
    goarm=""; \
    if [ "${TARGETARCH}" = "arm" ]; then \
      goarm="${TARGETVARIANT#v}"; \
    fi; \
    CGO_ENABLED=0 \
    GOOS="${TARGETOS}" \
    GOARCH="${TARGETARCH}" \
    GOARM="${goarm}" \
    GOCACHE=/tmp/go-build \
    GOPATH=/tmp/go \
    go build -trimpath \
      -ldflags="-s -w -X github.com/SukramJ/openccu-loom/internal/build.Version=v${LOOM_VERSION}" \
      -o /out/openccu-loom ./cmd/openccu-loom

# --- Stage 3: distroless runtime -------------------------------------------
FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab

ARG LOOM_VERSION

LABEL org.opencontainers.image.title="rootless-stack/openccu-loom" \
      org.opencontainers.image.description="Multi-arch rootless OpenCCU-Loom Homematic bridge daemon" \
      org.opencontainers.image.source="https://github.com/rootless-stack/openccu-lite" \
      org.opencontainers.image.version="${LOOM_VERSION}" \
      org.opencontainers.image.licenses="Apache-2.0"

WORKDIR /app
COPY --from=builder /out/openccu-loom /app/openccu-loom
COPY --from=builder /src/assets/openapi.yaml /app/assets/openapi.yaml
COPY --from=builder /src/LICENSE /src/NOTICE /src/THIRD-PARTY-NOTICES.md /app/
COPY --from=builder /src/licenses /app/licenses/
USER 65532:65532

EXPOSE 8119/tcp
EXPOSE 8120/tcp
EXPOSE 8129/tcp

ENTRYPOINT ["/app/openccu-loom"]
CMD ["run"]
