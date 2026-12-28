#!/bin/sh
# check-pins.sh — verifies Dockerfile ARG pins and vendored submodules stay
# synchronized with vendor/openccu-lite's package pins and vendor/openccu-loom.
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
df_lite="$repo/dockerfiles/openccu-lite/Dockerfile"
df_loom="$repo/dockerfiles/openccu-loom/Dockerfile"
df_logic="$repo/dockerfiles/openccu-logic/Dockerfile"

arg_val() {
    sed -n "s/^ARG $2=//p" "$1" | head -n 1
}

check_eq() {
    name=$1 got=$2 want=$3
    if [ "$got" != "$want" ]; then
        printf 'FAIL: %s mismatch: got=%s expected=%s\n' "$name" "$got" "$want" >&2
        exit 1
    fi
    printf 'OK:   %s=%s\n' "$name" "$got"
}

tag_of() {
    dir=$1
    if tag=$(git -C "$dir" describe --tags --exact-match 2>/dev/null); then
        printf '%s\n' "$tag"
        return 0
    fi
    head=$(git -C "$dir" rev-parse HEAD)
    tag=$(git -C "$dir" ls-remote --tags origin \
        | awk -v h="$head" '$1 == h { t = $2; sub(/^refs\/tags\//, "", t); sub(/\^\{\}$/, "", t); print t; exit }')
    if [ -z "$tag" ]; then
        printf 'FAIL: no tag matches HEAD (%s) in %s\n' "$head" "$dir" >&2
        exit 1
    fi
    printf '%s\n' "$tag"
}

occ_commit=$(git -C "$repo/vendor/occulited" rev-parse HEAD)
pivccu_tag=$(tag_of "$repo/vendor/pivccu")
hmcfgusb_commit=$(git -C "$repo/vendor/hmcfgusb" rev-parse HEAD)
loom_tag=$(tag_of "$repo/vendor/openccu-loom")
logic_tag=$(tag_of "$repo/vendor/lite-addon-logic")

lite_ver=$(sed -n 's/^VERSION=//p' "$repo/vendor/openccu-lite/LITE-VERSION" | head -n 1)
base_compat=$(sed -n 's/^BASE=//p' "$repo/vendor/openccu-lite/LITE-VERSION" | head -n 1)
base_tag=$(sed -n 's/^OPENCCU_BASE_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/openccu-base/openccu-base.mk" | head -n 1)
want_pivccu=$(sed -n 's/^DETECT_RADIO_MODULE_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/detect_radio_module/detect_radio_module.mk" | head -n 1)
want_hmcfgusb=$(sed -n 's/^HMCFGUSB_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/hmcfgusb/hmcfgusb.mk" | head -n 1)

check_eq OCCULITED_VERSION    "$(arg_val "$df_lite" OCCULITED_VERSION)"    "$occ_commit"
check_eq LITE_VERSION         "$(arg_val "$df_lite" LITE_VERSION)"         "$lite_ver"
check_eq BASE_VERSION         "$(arg_val "$df_lite" BASE_VERSION)"         "$base_compat"
check_eq OPENCCU_BASE_VERSION "$(arg_val "$df_lite" OPENCCU_BASE_VERSION)" "$base_tag"
check_eq PIVCCU_SUBMODULE     "$pivccu_tag"                                "$want_pivccu"
check_eq HMCFGUSB_SUBMODULE   "$hmcfgusb_commit"                           "$want_hmcfgusb"
check_eq LOOM_VERSION         "v$(arg_val "$df_loom" LOOM_VERSION)"        "$loom_tag"
check_eq LOGIC_VERSION        "v$(arg_val "$df_logic" LOGIC_VERSION)"      "$logic_tag"
