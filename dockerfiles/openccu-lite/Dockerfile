# Rootless multi-arch (amd64/arm64) openccu-lite image supporting all Homematic
# radio families: HmIP-RF, HmIP-Wired, BidCoS-RF, BidCoS-Wired, VirtualDevices,
# and optional BidCoS LAN-gateway mode (hmlangw).
#
# All third-party builds run as an unprivileged build user.
# Source trees (occulited, openccu-lite, pivccu, hmcfgusb, bmcond) are copied
# from checked-out git submodules under vendor/; only OpenCCU-Base is fetched
# at build time so eQ-3 HMSL 2.0 binaries stay out of the repository.
# Version ARG pins and submodule commits are verified by tests/check-pins.sh.

ARG OCCULITED_VERSION=b5b22a2ea9e8c765421f301b76d6e86f6ffe2930
ARG OPENCCU_BASE_VERSION=v3.0.3
ARG LITE_VERSION=3.0.3
ARG BASE_VERSION=3.89.16

FROM --platform=$BUILDPLATFORM docker.io/library/golang:1.27-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS go-builder

# hadolint ignore=DL3018
RUN addgroup -g 1001 build && \
    adduser -u 1001 -G build -H -D -s /sbin/nologin build && \
    apk add --no-cache ca-certificates && \
    install -d -o build -g build /src /out /out/tclrega /out/catalog

FROM go-builder AS bridge-builder
USER build
WORKDIR /src
ENV CGO_ENABLED=0 GOCACHE=/tmp/go-build GOPATH=/tmp/go
COPY --chown=build:build src/uds-pty-bridge/go.mod src/uds-pty-bridge/go.sum ./
RUN go mod download
COPY --chown=build:build src/uds-pty-bridge/ ./
RUN go build -mod=readonly -trimpath -ldflags "-s -w" -o /tmp/uds-pty-bridge-test . && \
    BRIDGE_BIN=/tmp/uds-pty-bridge-test go test -mod=readonly -count=1 ./... && \
    rm -f /tmp/uds-pty-bridge-test
ARG TARGETOS
ARG TARGETARCH
ARG TARGETVARIANT
RUN GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GOARM="${TARGETVARIANT#v}" \
      go build -mod=readonly -trimpath -ldflags "-s -w" -o /out/uds-pty-bridge .

FROM go-builder AS log-builder
USER build
WORKDIR /src
ENV CGO_ENABLED=0 GOCACHE=/tmp/go-build GOPATH=/tmp/go
COPY --chown=build:build src/log-collector/go.mod src/log-collector/go.sum ./
RUN go mod download
COPY --chown=build:build src/log-collector/ ./
RUN go test -mod=readonly ./...
ARG TARGETOS
ARG TARGETARCH
ARG TARGETVARIANT
RUN GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GOARM="${TARGETVARIANT#v}" \
      go build -mod=readonly -trimpath -ldflags "-s -w" -o /out/log-collector .

FROM go-builder AS probe-builder
USER build
WORKDIR /src
ENV CGO_ENABLED=0 GOCACHE=/tmp/go-build GOPATH=/tmp/go
COPY --chown=build:build src/bmcond-probe/ ./
RUN go test -mod=readonly ./...
ARG TARGETOS
ARG TARGETARCH
ARG TARGETVARIANT
RUN GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GOARM="${TARGETVARIANT#v}" \
      go build -mod=readonly -trimpath -ldflags "-s -w" -o /out/bmcond-probe .

FROM --platform=$BUILDPLATFORM docker.io/library/node:24-alpine@sha256:deb5d6677935319519001805859a80efb24b45a7e9e291f574809f3b938eba6f AS occulited-ui
# hadolint ignore=DL3018
RUN apk add --no-cache patch && install -d -o node -g node /src
WORKDIR /src
USER node
COPY --chown=node:node vendor/occulited/ui/package*.json ./ui/
RUN npm ci --prefix ui
COPY --chown=node:node vendor/occulited ./
COPY dockerfiles/openccu-lite/patches/ /tmp/patches/
# Apply the occulited PRs before the container-specific addon integrations.
RUN patch -F 0 -p1 < /tmp/patches/runtime-capabilities.patch && \
    patch -F 0 -p1 < /tmp/patches/file-log-source.patch && \
    patch -F 0 -p1 < /tmp/patches/homematic-manager.patch && \
    patch -F 0 -p1 < /tmp/patches/logic-addon.patch
WORKDIR /src/ui
RUN npm test && npm run build

FROM go-builder AS occulited-builder
USER build
WORKDIR /src
ENV CGO_ENABLED=0 GOCACHE=/tmp/go-build GOPATH=/tmp/go
COPY --chown=build:build vendor/occulited/go.mod vendor/occulited/go.sum ./
RUN go mod download
COPY --chown=build:build vendor/occulited ./
COPY --from=occulited-ui --chown=build:build /src/cmd/occulited/ ./cmd/occulited/
COPY --from=occulited-ui --chown=build:build /src/internal/auth/ ./internal/auth/
COPY --from=occulited-ui --chown=build:build /src/internal/system/ ./internal/system/
COPY --from=occulited-ui --chown=build:build /src/internal/httpapi/ ./internal/httpapi/
RUN rm -rf internal/ui/dist
COPY --from=occulited-ui --chown=build:build /src/internal/ui/dist/ ./internal/ui/dist/
RUN go test -run '^TestExternal' ./internal/radio && \
    cp deploy/tclrega/tclrega.c deploy/tclrega/sha256.h /out/tclrega/ && \
    cp catalog/catalog.json /out/catalog/catalog.json
ARG OCCULITED_VERSION
ARG TARGETOS
ARG TARGETARCH
ARG TARGETVARIANT
RUN go test -run '^TestFileLog$' ./internal/system
RUN GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GOARM="${TARGETVARIANT#v}" \
      go build -trimpath \
      -ldflags "-s -w -X main.version=${OCCULITED_VERSION} -X main.commit=${OCCULITED_VERSION}" \
      -o /out/occulited ./cmd/occulited

FROM docker.io/library/debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS native-base

# hadolint ignore=DL3008
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      build-essential \
      ca-certificates \
      cmake \
      git \
      libcjson-dev \
      libssl-dev \
      libusb-1.0-0-dev \
      pkg-config \
      python3 \
      python3-html2text \
      tcl8.6 \
      tcl8.6-dev && \
    rm -rf /var/lib/apt/lists/* && \
    groupadd -g 1001 build && \
    useradd -u 1001 -g build -M -s /usr/sbin/nologin build && \
    install -d -o build -g build /src /out /out/bin /out/lib /out/overlay /out/licenses

# Dedicated stage so OpenCCU-Base (and openccu-lite overlay/hmlangw) stays cached
# across bmcond, occulited, pivccu, and hmcfgusb bumps.
FROM native-base AS openccu-base-builder

ARG OPENCCU_BASE_VERSION

COPY --chown=build:build vendor/openccu-lite /src/openccu-lite

USER build
WORKDIR /src

# 1. openccu-lite overlay files, backup scripts, coprocessor firmware & hmlangw
RUN EXTRA_LDFLAGS=""; \
    if [ "$(uname -m)" = "aarch64" ]; then EXTRA_LDFLAGS="-Wl,-z,max-page-size=65536"; fi && \
    make -C /src/openccu-lite/buildroot-external/package/hmlangw \
      CXX=g++ CXXFLAGS="-O2 -Wall -pipe" hmlangw.o hmframe.o && \
    g++ ${EXTRA_LDFLAGS} -o /out/bin/hmlangw \
      /src/openccu-lite/buildroot-external/package/hmlangw/hmlangw.o \
      /src/openccu-lite/buildroot-external/package/hmlangw/hmframe.o \
      -lpthread && \
    chmod 0755 /out/bin/hmlangw && \
    mkdir -p /out/overlay/etc/config_templates /out/overlay/opt/HMServer/pages \
      /out/overlay/bin /out/overlay/firmware && \
    cp /src/openccu-lite/buildroot-external/overlay/lite/etc/hmipserver.default \
      /out/overlay/etc/hmipserver.default && \
    cp /src/openccu-lite/buildroot-external/overlay/lite/etc/config_templates/rfd.conf \
      /src/openccu-lite/buildroot-external/overlay/lite/etc/config_templates/log4j2.xml \
      /src/openccu-lite/buildroot-external/overlay/base/etc/config_templates/InterfacesList.xml \
      /src/openccu-lite/buildroot-external/overlay/RFD/etc/config_templates/multimacd.conf \
      /out/overlay/etc/config_templates/ && \
    cp /src/openccu-lite/buildroot-external/overlay/lite/opt/HMServer/pages/Group*.ftl \
      /out/overlay/opt/HMServer/pages/ && \
    cp -a /src/openccu-lite/buildroot-external/overlay/base-openccu/firmware/. \
      /out/overlay/firmware/ && \
    for script in createBackup.sh restoreBackup.sh; do \
      sed -e '1s|^#!/bin/sh|#!/bin/bash|' \
        -e 's|sha256sum -s -c |sha256sum --status -c |g' \
        "/src/openccu-lite/buildroot-external/overlay/base-openccu/bin/${script}" \
        >"/out/overlay/bin/${script}" && \
      chmod 0755 "/out/overlay/bin/${script}"; \
    done

# 2. OpenCCU-Base: all radio daemons, Tcl modules, device types, HMServer/HMIPServer JARs
RUN git clone --depth 1 --branch "${OPENCCU_BASE_VERSION}" \
      https://git.openccu-lite.de/openccu-lite/OpenCCU-Base.git /src/openccu-base && \
    /src/openccu-lite/buildroot-external/board/lite/hmip-clients-guard.sh /src/openccu-base && \
    python3 /src/openccu-lite/buildroot-external/package/openccu-base/scripts/prune_source.py \
      /src/openccu-lite/buildroot-external/package/openccu-base/openccu-base-paths.txt \
      /src/openccu-base && \
    ARCH_TRIPLET="$(gcc -dumpmachine)" && \
    EXTRA_LDFLAGS="" && \
    if [ "$(uname -m)" = "aarch64" ]; then EXTRA_LDFLAGS="-Wl,-z,max-page-size=65536"; fi && \
    mkdir -p /out/rootfs/firmware && \
    cp -a /src/openccu-base/firmware/. /out/rootfs/firmware/ && \
    /src/openccu-lite/buildroot-external/package/openccu-base/rootfs-patches/stage_lite_www.sh \
      /src/openccu-base /out/rootfs /usr/bin/tclsh8.6 /usr/bin/python3 && \
    cmake -S /src/openccu-base -B /src/openccu-base/build \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_EXE_LINKER_FLAGS="${EXTRA_LDFLAGS}" \
      -DCMAKE_SHARED_LINKER_FLAGS="${EXTRA_LDFLAGS}" \
      -DDEPLOY_TO_REPO=OFF \
      -DBUILD_DEFAULT_COMPONENTS=OFF \
      -DBUILD_TCL_MODULES=ON \
      -DBUILD_WEBUI_AND_DEVICETYPES=ON \
      -DBUILD_WEBUI=OFF \
      -DHAS_USB_SUPPORT=ON \
      -DBUILD_SETINTERFACECLOCK=ON \
      -DBUILD_CRYPTTOOL=ON \
      -DBUILD_EQ3CONFIGCMD=ON \
      -DBUILD_HS485D=ON \
      -DBUILD_HS485DLOADER=ON \
      -DBUILD_MULTIMACD=ON \
      -DBUILD_RFD=ON \
      -DBUILD_HMSERVER=ON \
      -DBUILD_HMIP_TOOLS=ON \
      -DOPENCCU_PYTHON_EXECUTABLE=/usr/bin/python3 \
      -DOPENCCU_TCLSH_EXECUTABLE=/usr/bin/tclsh8.6 \
      -DTARGET_PLATFORM="${ARCH_TRIPLET}" \
      -DROOTFS_DIR=/out/rootfs && \
    cmake --build /src/openccu-base/build --target package -j"$(nproc)" && \
    cp /src/openccu-base/licenses/HMSL2.txt /out/licenses/HMSL2.txt && \
    case "$(uname -m)" in \
      aarch64)            NRJAVA_ENTRY="native/linux/ARM_64/libNRJavaSerialv8.so" ;; \
      armv7l|armv8l|arm*) NRJAVA_ENTRY="native/linux/ARM_32/libNRJavaSerialv7_HF.so" ;; \
      x86_64)             NRJAVA_ENTRY="native/linux/x86_64/libNRJavaSerial.so" ;; \
      *) echo "Unsupported arch: $(uname -m)" >&2; exit 1 ;; \
    esac && \
    python3 -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1]); open(sys.argv[3], "wb").write(z.read(sys.argv[2]))' \
      /out/rootfs/opt/HMServer/HMIPServer.jar "${NRJAVA_ENTRY}" /out/lib/libNRJavaSerial.so && \
    if [ "$(uname -m)" = "aarch64" ]; then \
      find /out/bin /out/lib /out/rootfs/bin /out/rootfs/lib /out/rootfs/usr/lib/tcl8.2/homematic \
        -type f -exec sh -eu -c ' \
          for elf do \
            aligns=$(readelf -lW "$elf" 2>/dev/null | awk '\''$1 == "LOAD" { print $NF }'\''); \
            [ -n "$aligns" ] || continue; \
            min_align=65536; \
            if [ "$elf" = "/out/lib/libNRJavaSerial.so" ]; then min_align=16384; fi; \
            for a in $aligns; do \
              if [ "$((a))" -lt "$min_align" ]; then \
                echo "ERROR: $elf PT_LOAD alignment $a < $min_align (breaks 16 KiB page kernels like Pi 5)" >&2; \
                exit 1; \
              fi; \
            done; \
          done' _ {} +; \
    fi

FROM native-base AS native-builder

USER build
WORKDIR /src

# Interleave COPY + RUN from least- to most-frequently changing so bmcond or
# occulited bumps keep detect_radio_module and flash-hmcfgusb cached.

# 1. detect_radio_module (from vendor/pivccu)
COPY --chown=build:build vendor/pivccu/detect_radio_module /src/pivccu/detect_radio_module
RUN EXTRA_LDFLAGS=""; \
    if [ "$(uname -m)" = "aarch64" ]; then EXTRA_LDFLAGS="-Wl,-z,max-page-size=65536"; fi && \
    make -j"$(nproc)" -C /src/pivccu/detect_radio_module \
      CXX=g++ CXXFLAGS="-O2 -Wall -pthread" LDFLAGS="-pthread ${EXTRA_LDFLAGS}" && \
    install -m 0755 /src/pivccu/detect_radio_module/detect_radio_module /out/bin/detect_radio_module

# 2. flash-hmcfgusb (HM-CFG-USB-2 firmware flasher, from vendor/hmcfgusb)
COPY --chown=build:build vendor/hmcfgusb /src/hmcfgusb
RUN EXTRA_LDFLAGS=""; \
    if [ "$(uname -m)" = "aarch64" ]; then EXTRA_LDFLAGS="-Wl,-z,max-page-size=65536"; fi && \
    make -j"$(nproc)" -C /src/hmcfgusb CC=gcc \
      CFLAGS="-O2 -Wall -I/usr/include/libusb-1.0" LDFLAGS="${EXTRA_LDFLAGS}" flash-hmcfgusb && \
    install -m 0755 /src/hmcfgusb/flash-hmcfgusb /out/bin/flash-hmcfgusb

# 3. libbindlo.so (loopback bind() + 127.0.0.1:80->8183 connect() redirect),
#    and tclrega.so (clean-room session check shim for Tcl addons)
COPY --chown=build:build dockerfiles/openccu-lite/bindlo.c /src/bindlo.c
COPY --from=occulited-builder --chown=build:build /out/tclrega /src/tclrega
RUN EXTRA_LDFLAGS=""; \
    if [ "$(uname -m)" = "aarch64" ]; then EXTRA_LDFLAGS="-Wl,-z,max-page-size=65536"; fi && \
    gcc -O2 -fPIC -shared -Wall -Werror ${EXTRA_LDFLAGS} -o /out/lib/libbindlo.so /src/bindlo.c -ldl && \
    gcc -O2 -fPIC -shared -Wall -Wextra ${EXTRA_LDFLAGS} -I/usr/include/tcl8.6 -o /out/lib/tclrega.so /src/tclrega/tclrega.c

# 4. bmcond (optional driverless radio transport, from vendor/bmcond)
COPY --chown=build:build vendor/bmcond /src/bmcond
RUN EXTRA_LDFLAGS=""; \
    if [ "$(uname -m)" = "aarch64" ]; then EXTRA_LDFLAGS="-Wl,-z,max-page-size=65536"; fi && \
    make -j"$(nproc)" -C /src/bmcond LDFLAGS="${EXTRA_LDFLAGS}" concentrator && \
    install -m 0755 /src/bmcond/bin/busmatic-concentrator /out/bin/busmatic-concentrator && \
    if [ "$(uname -m)" = "aarch64" ]; then \
      find /out/bin /out/lib -type f -exec sh -eu -c ' \
        for elf do \
          aligns=$(readelf -lW "$elf" 2>/dev/null | awk '\''$1 == "LOAD" { print $NF }'\''); \
          [ -n "$aligns" ] || continue; \
          for a in $aligns; do \
            if [ "$((a))" -lt 65536 ]; then \
              echo "ERROR: $elf PT_LOAD alignment $a < 65536 (breaks 16 KiB page kernels like Pi 5)" >&2; \
              exit 1; \
            fi; \
          done; \
        done' _ {} +; \
    fi

FROM docker.io/library/debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

ARG LITE_VERSION
ARG BASE_VERSION

# hadolint ignore=DL3008
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      bash \
      ca-certificates \
      curl \
      iproute2 \
      libcjson1 \
      libssl3t64 \
      libusb-1.0-0 \
      openjdk-21-jre-headless \
      procps \
      rsync \
      stm32flash \
      tcl8.6 \
      tzdata && \
    rm -rf /var/lib/apt/lists/* && \
    find /usr/lib/jvm -name 'classes_nocoops.jsa' -delete && \
    groupadd -g 1000 openccu && \
    useradd -u 1000 -g openccu -M -d /usr/local/etc/occulite -s /usr/sbin/nologin openccu && \
    mkdir -p \
      /opt/HMServer /opt/HmIP \
      /usr/lib/openccu-lite /usr/libexec/openccu-lite \
      /usr/share/openccu-lite/licenses \
      /etc/config_templates /etc/occulite \
      /usr/local/etc/config /usr/local/etc/occulite /usr/local/tmp \
      /var/etc /var/status /var/run /run/occulite /www && \
    rm -rf /etc/config && \
    ln -snf /usr/local/etc/config /etc/config && \
    ln -snf /usr/bin/tclsh8.6 /bin/tclsh && \
    ln -snf /etc/config/addons/www /www/addons && \
    printf '/usr/lib/openccu-lite\n' >/etc/ld.so.conf.d/openccu-lite.conf && \
    printf 'VERSION=%s\nLITE=%s\nPRODUCT=oci\nPLATFORM=oci\nVARIANT=lite\n' \
      "${BASE_VERSION}" "${LITE_VERSION}" >/VERSION

# occulited binary and bundled addon catalog
COPY --from=log-builder /out/log-collector /usr/bin/log-collector
COPY --from=occulited-builder /out/occulited /usr/bin/occulited
COPY --from=occulited-builder /out/catalog/catalog.json /etc/occulite/catalog.json

# Native shims, radio detector, flasher, and hmlangw
COPY --from=native-builder /out/lib/libbindlo.so /usr/lib/openccu-lite/libbindlo.so
COPY --from=openccu-base-builder /out/lib/libNRJavaSerial.so /usr/lib/openccu-lite/libNRJavaSerial.so
COPY --from=native-builder /out/lib/tclrega.so /usr/lib/openccu-lite/tclrega.so
COPY --from=native-builder /out/bin/detect_radio_module /bin/detect_radio_module
COPY --from=native-builder /out/bin/flash-hmcfgusb /usr/bin/flash-hmcfgusb
COPY --from=native-builder /out/bin/busmatic-concentrator /usr/bin/busmatic-concentrator
COPY --from=probe-builder /out/bmcond-probe /usr/bin/bmcond-probe
COPY --from=bridge-builder /out/uds-pty-bridge /usr/bin/uds-pty-bridge
COPY --from=openccu-base-builder /out/bin/hmlangw /bin/hmlangw

# OpenCCU-Base binaries, shared libraries, Tcl homematic package, JARs, firmware, and lite /www
COPY --from=openccu-base-builder /out/rootfs/bin/ /bin/
COPY --from=openccu-base-builder /out/rootfs/lib/ /usr/lib/openccu-lite/
COPY --from=openccu-base-builder /out/rootfs/usr/lib/tcl8.2/homematic/ /usr/lib/tcltk/homematic/
COPY --from=openccu-base-builder /out/rootfs/opt/HMServer/ /opt/HMServer/
COPY --from=openccu-base-builder /out/rootfs/opt/HmIP/ /opt/HmIP/
COPY --from=openccu-base-builder /out/rootfs/firmware/ /firmware/
COPY --from=openccu-base-builder /out/rootfs/www/ /www/
COPY --from=openccu-base-builder /src/openccu-base/etc/config_templates/ /etc/config_templates/
COPY --from=openccu-base-builder /out/licenses/HMSL2.txt /usr/share/openccu-lite/licenses/HMSL2.txt

# openccu-lite overrides (HMSL 2.0 modified pages/configs, backup scripts, coprocessor firmware)
COPY --from=openccu-base-builder /out/overlay/etc/hmipserver.default /etc/hmipserver.default
COPY --from=openccu-base-builder /out/overlay/etc/config_templates/ /etc/config_templates/
COPY --from=openccu-base-builder /out/overlay/opt/HMServer/pages/ /opt/HMServer/pages/
COPY --from=openccu-base-builder /out/overlay/firmware/ /firmware/
COPY --from=openccu-base-builder /out/overlay/bin/ /bin/

COPY dockerfiles/openccu-lite/HMServer.conf /etc/HMServer.conf
COPY dockerfiles/openccu-lite/reboot-shim.sh /sbin/reboot
COPY --chmod=0755 dockerfiles/openccu-lite/compose-start.sh dockerfiles/openccu-lite/run-bmcond.sh /usr/libexec/openccu-lite/
COPY --chmod=0755 dockerfiles/openccu-lite/radio-*.sh /usr/libexec/openccu-lite/
COPY dockerfiles/openccu-lite/run-radio-init.sh /usr/libexec/openccu-lite/run-radio-init.sh
COPY dockerfiles/openccu-lite/run-multimacd.sh /usr/libexec/openccu-lite/run-multimacd.sh
COPY dockerfiles/openccu-lite/run-rfd.sh /usr/libexec/openccu-lite/run-rfd.sh
COPY dockerfiles/openccu-lite/run-hmipserver.sh /usr/libexec/openccu-lite/run-hmipserver.sh
COPY dockerfiles/openccu-lite/run-hs485d.sh /usr/libexec/openccu-lite/run-hs485d.sh
COPY dockerfiles/openccu-lite/run-hmlangw.sh /usr/libexec/openccu-lite/run-hmlangw.sh
COPY dockerfiles/openccu-lite/run-occulited.sh /usr/libexec/openccu-lite/run-occulited.sh

RUN rm -f /etc/config_templates/hmip_networkkey.conf && \
    mkdir -p /usr/lib/tcl8.6 /boot && \
    ln -s /VERSION /boot/VERSION && \
    ln -snf /usr/lib/tcltk/homematic /usr/lib/tcl8.6/homematic && \
    ln -snf /usr/lib/openccu-lite/tclrpc.so /lib/tclrpc.so && \
    ln -snf /usr/lib/openccu-lite/tclrega.so /lib/tclrega.so && \
    ldconfig && \
    chmod 0755 /usr/bin/occulited /usr/bin/flash-hmcfgusb /usr/bin/busmatic-concentrator /usr/bin/uds-pty-bridge /sbin/reboot \
      /bin/detect_radio_module /bin/hmlangw \
      /bin/multimacd /bin/rfd /bin/hs485d /bin/hs485dLoader \
      /bin/eq3configcmd /bin/crypttool /bin/SetInterfaceClock \
      /bin/createBackup.sh /bin/restoreBackup.sh \
      /usr/libexec/openccu-lite/run-radio-init.sh \
      /usr/libexec/openccu-lite/run-multimacd.sh \
      /usr/libexec/openccu-lite/run-rfd.sh \
      /usr/libexec/openccu-lite/run-hmipserver.sh \
      /usr/libexec/openccu-lite/run-hs485d.sh \
      /usr/libexec/openccu-lite/run-hmlangw.sh \
      /usr/libexec/openccu-lite/run-occulited.sh && \
    chown -R openccu:openccu /usr/local /run/occulite /var/etc /var/status

USER 1000:1000
WORKDIR /tmp
STOPSIGNAL SIGTERM
CMD ["/usr/libexec/openccu-lite/run-occulited.sh"]
