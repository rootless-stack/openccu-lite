# Rootless multi-arch (linux/amd64, linux/arm64, linux/arm/v7) openccu-logic
# container image built from vendor/lite-addon-logic (pure Go + web UI) into
# distroless:nonroot.
#
# All third-party builds run as an unprivileged build user.

ARG LOGIC_VERSION=1.0.0-rc.0

# --- Stage 1: build the web UI natively from vendor/lite-addon-logic --------
FROM --platform=$BUILDPLATFORM docker.io/library/node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33 AS ui

# hadolint ignore=DL3018
RUN addgroup -g 1001 build && \
    adduser -u 1001 -G build -H -D -s /sbin/nologin build && \
    apk add --no-cache ca-certificates && \
    install -d -o build -g build /src/ui /tmp/npm-cache

USER build
WORKDIR /src/ui

COPY --chown=build:build \
    vendor/lite-addon-logic/ui/package.json \
    vendor/lite-addon-logic/ui/package-lock.json \
    ./
RUN npm_config_cache=/tmp/npm-cache npm ci --no-audit --no-fund

COPY --chown=build:build vendor/lite-addon-logic/ui/ ./
RUN npm run build

# --- Stage 2: cross-compile pure-Go daemon ----------------------------------
FROM --platform=$BUILDPLATFORM docker.io/library/golang:1.27-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS builder

# hadolint ignore=DL3018
RUN addgroup -g 1001 build && \
    adduser -u 1001 -G build -H -D -s /sbin/nologin build && \
    apk add --no-cache ca-certificates && \
    install -d -o build -g build /src /out /tmp/go /tmp/go-build

USER build
WORKDIR /src
ENV CGO_ENABLED=0 GOCACHE=/tmp/go-build GOPATH=/tmp/go

COPY --chown=build:build vendor/lite-addon-logic/go.mod vendor/lite-addon-logic/go.sum ./
RUN go mod download

COPY --chown=build:build vendor/lite-addon-logic/cmd ./cmd
COPY --chown=build:build vendor/lite-addon-logic/internal ./internal
COPY --chown=build:build vendor/lite-addon-logic/docs ./docs
COPY --chown=build:build vendor/lite-addon-logic/LICENSE ./LICENSE

ARG TARGETOS
ARG TARGETARCH
ARG TARGETVARIANT
ARG LOGIC_VERSION

RUN set -eu; \
    goarm=""; \
    if [ "${TARGETARCH}" = "arm" ]; then \
      goarm="${TARGETVARIANT#v}"; \
    fi; \
    GOOS="${TARGETOS}" \
    GOARCH="${TARGETARCH}" \
    GOARM="${goarm}" \
    go build -trimpath \
      -ldflags="-s -w -X main.version=${LOGIC_VERSION}" \
      -o /out/logic ./cmd/logic

# --- Stage 3: distroless runtime -------------------------------------------
FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab

ARG LOGIC_VERSION

LABEL org.opencontainers.image.title="rootless-stack/openccu-logic" \
      org.opencontainers.image.description="Multi-arch rootless openccu-lite Logic addon (programs & system variables)" \
      org.opencontainers.image.source="https://github.com/rootless-stack/openccu-lite" \
      org.opencontainers.image.version="${LOGIC_VERSION}" \
      org.opencontainers.image.licenses="MIT"

WORKDIR /app
# ccu-addon-kit uses this marker to select OpenCCU-Lite session validation.
COPY dockerfiles/openccu-logic/VERSION /VERSION
COPY --from=builder /out/logic /app/logic
COPY --from=ui /src/ui/dist /app/www
COPY --from=builder /src/LICENSE /app/LICENSE
USER 65532:65532

ENTRYPOINT ["/app/logic"]
CMD ["-www", "/app/www"]
