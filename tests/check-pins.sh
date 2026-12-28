#!/bin/sh
# check-pins.sh — verifies Dockerfile ARG pins stay synchronized with the
# vendor/occulited and vendor/openccu-lite submodules and their package pins.
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
df="$repo/dockerfiles/openccu-lite/Dockerfile"

arg_val() {
    sed -n "s/^ARG $1=//p" "$df" | head -n 1
}

check_eq() {
    name=$1 got=$2 want=$3
    if [ "$got" != "$want" ]; then
        printf 'FAIL: %s mismatch: Dockerfile=%s expected=%s\n' "$name" "$got" "$want" >&2
        exit 1
    fi
    printf 'OK:   %s=%s\n' "$name" "$got"
}

occ_commit=$(git -C "$repo/vendor/occulited" rev-parse HEAD)
lite_commit=$(git -C "$repo/vendor/openccu-lite" rev-parse HEAD)

lite_ver=$(sed -n 's/^VERSION=//p' "$repo/vendor/openccu-lite/LITE-VERSION" | head -n 1)
base_compat=$(sed -n 's/^BASE=//p' "$repo/vendor/openccu-lite/LITE-VERSION" | head -n 1)
base_tag=$(sed -n 's/^OPENCCU_BASE_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/openccu-base/openccu-base.mk" | head -n 1)
pivccu_tag=$(sed -n 's/^DETECT_RADIO_MODULE_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/detect_radio_module/detect_radio_module.mk" | head -n 1)
hmcfgusb_rev=$(sed -n 's/^HMCFGUSB_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/hmcfgusb/hmcfgusb.mk" | head -n 1)

check_eq OCCULITED_VERSION    "$(arg_val OCCULITED_VERSION)"    "$occ_commit"
check_eq OPENCCU_LITE_COMMIT  "$(arg_val OPENCCU_LITE_COMMIT)"  "$lite_commit"
check_eq LITE_VERSION         "$(arg_val LITE_VERSION)"         "$lite_ver"
check_eq BASE_VERSION         "$(arg_val BASE_VERSION)"         "$base_compat"
check_eq OPENCCU_BASE_VERSION "$(arg_val OPENCCU_BASE_VERSION)" "$base_tag"
check_eq PIVCCU_VERSION       "$(arg_val PIVCCU_VERSION)"       "$pivccu_tag"
check_eq HMCFGUSB_VERSION     "$(arg_val HMCFGUSB_VERSION)"     "$hmcfgusb_rev"
