#!/usr/bin/env bash
set -euo pipefail

# Build or test the disposable LAN discovery responder against the pinned
# vendor/occulited module without modifying vendor/occulited in place.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
OCCULITED_DIR="$REPO_ROOT/vendor/occulited"
GO_IMAGE="docker.io/library/golang:1.27-alpine@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa"

usage() {
	cat >&2 <<'EOF'
Usage:
  run.sh test
  run.sh build [linux/arm/v7|linux/arm64|linux/amd64] [output-path]
EOF
	exit 2
}

stage_tree() {
	local stage="$1"
	mkdir -p "$stage/src"
	cp -a "$OCCULITED_DIR/." "$stage/src/"
	mkdir -p "$stage/src/cmd/discovery-sim"
	cp "$SCRIPT_DIR"/*.go "$stage/src/cmd/discovery-sim/"
}

run_in_go() {
	local stage="$1"
	local cmd="$2"
	if command -v go >/dev/null 2>&1; then
		(cd "$stage/src" && eval "$cmd")
		return
	fi
	if ! command -v docker >/dev/null 2>&1; then
		echo "Neither go nor docker is available." >&2
		exit 1
	fi
	# Stream source via tar so macOS Docker sandboxing does not reject bind mounts.
	COPYFILE_DISABLE=1 tar -C "$stage/src" -cf - . |
		docker run --rm -i "$GO_IMAGE" sh -eu -c "
			mkdir -p /work
			tar -C /work -xf -
			cd /work
			$cmd
		"
}

cmd="${1:-}"
case "$cmd" in
test)
	STAGE="$(mktemp -d)"
	trap 'rm -rf "$STAGE"' EXIT
	stage_tree "$STAGE"
	run_in_go "$STAGE" "go test -v -count=1 ./cmd/discovery-sim/..."
	;;
build)
	TARGET="${2:-linux/arm/v7}"
	OUT="${3:-}"
	case "$TARGET" in
	linux/arm/v7)
		GOOS=linux
		GOARCH=arm
		GOARM=7
		SUFFIX=armv7
		;;
	linux/arm64)
		GOOS=linux
		GOARCH=arm64
		GOARM=""
		SUFFIX=arm64
		;;
	linux/amd64)
		GOOS=linux
		GOARCH=amd64
		GOARM=""
		SUFFIX=amd64
		;;
	*)
		echo "Unsupported target: $TARGET" >&2
		usage
		;;
	esac
	if [ -z "$OUT" ]; then
		OUT="/tmp/discovery-sim-$SUFFIX"
	fi

	STAGE="$(mktemp -d)"
	trap 'rm -rf "$STAGE"' EXIT
	stage_tree "$STAGE"

	BUILD_ENV=(CGO_ENABLED=0 "GOOS=$GOOS" "GOARCH=$GOARCH")
	if [ -n "$GOARM" ]; then
		BUILD_ENV+=("GOARM=$GOARM")
	fi

	if command -v go >/dev/null 2>&1; then
		(cd "$STAGE/src" && env "${BUILD_ENV[@]}" go build -trimpath -o "$OUT" ./cmd/discovery-sim)
	else
		COPYFILE_DISABLE=1 tar -C "$STAGE/src" -cf - . |
			docker run --rm -i "$GO_IMAGE" sh -eu -c "
				mkdir -p /work
				tar -C /work -xf -
				cd /work
				${BUILD_ENV[*]} go build -trimpath -o /tmp/out ./cmd/discovery-sim
				cat /tmp/out
			" >"$OUT"
	fi
	chmod 0755 "$OUT"
	echo "Built $TARGET -> $OUT"
	;;
*)
	usage
	;;
esac
