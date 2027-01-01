#!/bin/sh
# Verify Dockerfile pins, vendored release tags and the documented bmcond version.
set -eu

# Clear git hook environment variables so `git -C <submodule>` resolves the
# submodule repository rather than the parent repo during pre-commit.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX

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

check_tag_at_head() {
    name=$1 dir=$2 want=$3
    head=$(git -C "$dir" rev-parse HEAD)
    if got=$(git -C "$dir" rev-parse --verify "refs/tags/${want}^{commit}" 2>/dev/null); then
        if [ "$got" = "$head" ]; then
            printf 'OK:   %s=%s (%s)\n' "$name" "$want" "$head"
            return 0
        fi
        printf 'FAIL: %s mismatch: HEAD=%s tag %s=%s\n' "$name" "$head" "$want" "$got" >&2
        exit 1
    fi
    got=$(git -C "$dir" ls-remote --tags origin "refs/tags/${want}" "refs/tags/${want}^{}" \
        | awk '{ sha = $1 } END { print sha }')
    if [ "$got" != "$head" ]; then
        printf 'FAIL: %s mismatch: HEAD=%s tag %s=%s\n' "$name" "$head" "$want" "${got:-<missing>}" >&2
        exit 1
    fi
    printf 'OK:   %s=%s (%s)\n' "$name" "$want" "$head"
}

occ_commit=$(git -C "$repo/vendor/occulited" rev-parse HEAD)
hmcfgusb_commit=$(git -C "$repo/vendor/hmcfgusb" rev-parse HEAD)

lite_ver=$(sed -n 's/^VERSION=//p' "$repo/vendor/openccu-lite/LITE-VERSION" | head -n 1)
base_compat=$(sed -n 's/^BASE=//p' "$repo/vendor/openccu-lite/LITE-VERSION" | head -n 1)
base_tag=$(sed -n 's/^OPENCCU_BASE_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/openccu-base/openccu-base.mk" | head -n 1)
want_pivccu=$(sed -n 's/^DETECT_RADIO_MODULE_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/detect_radio_module/detect_radio_module.mk" | head -n 1)
want_hmcfgusb=$(sed -n 's/^HMCFGUSB_VERSION = //p' "$repo/vendor/openccu-lite/buildroot-external/package/hmcfgusb/hmcfgusb.mk" | head -n 1)

check_eq OCCULITED_VERSION    "$(arg_val "$df_lite" OCCULITED_VERSION)"    "$occ_commit"
check_eq LITE_VERSION         "$(arg_val "$df_lite" LITE_VERSION)"         "$lite_ver"
check_eq BASE_VERSION         "$(arg_val "$df_lite" BASE_VERSION)"         "$base_compat"
check_eq OPENCCU_BASE_VERSION "$(arg_val "$df_lite" OPENCCU_BASE_VERSION)" "$base_tag"
check_tag_at_head PIVCCU_SUBMODULE "$repo/vendor/pivccu"           "$want_pivccu"
check_eq HMCFGUSB_SUBMODULE   "$hmcfgusb_commit"                           "$want_hmcfgusb"
loom_ver=$(arg_val "$df_loom" LOOM_VERSION)
check_tag_at_head LOOM_VERSION "$repo/vendor/openccu-loom" "v$loom_ver"
# Literal Markdown code spans.
# shellcheck disable=SC2016
loom_tags=$(printf '`:%s`, `:%s`, `:%s`' "${loom_ver%%.*}" "${loom_ver%.*}" "$loom_ver")
loom_doc=$(awk -F ' *[|] *' '/^[|].*ghcr[.]io\/rootless-stack\/openccu-loom/ {print $3}' "$repo/README.md")
check_eq LOOM_DOC_TAGS "$loom_doc" "$loom_tags"
check_tag_at_head LOGIC_VERSION    "$repo/vendor/lite-addon-logic" "v$(arg_val "$df_logic" LOGIC_VERSION)"

# bmcond builds its version from version.txt and uses unprefixed release tags.
bmcond_ver=$(cat "$repo/vendor/bmcond/version.txt")
if ! printf '%s\n' "$bmcond_ver" | grep -Eq '^[0-9]{4}\.[0-9]{1,2}\.[0-9]+$'; then
    echo "FAIL: invalid bmcond release version" >&2
    exit 1
fi
check_tag_at_head BMCOND_SUBMODULE "$repo/vendor/bmcond" "$bmcond_ver"
# Match the literal Markdown code spans.
# shellcheck disable=SC2016
bmcond_doc=$(sed -nE 's/.*`busmatic-concentrator` `([0-9.]+)`.*/\1/p' "$repo/docs/radio-modules.md")
check_eq BMCOND_DOC_VERSION "$bmcond_doc" "$bmcond_ver"
