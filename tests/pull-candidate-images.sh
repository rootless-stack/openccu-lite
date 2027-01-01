#!/usr/bin/env bash
# Resolve the exact candidate digests consumed by promotion. For images this
# run did not build, use the same release references as the Compose stack.
set -euo pipefail

compose=$(docker compose --env-file /dev/null -f docker-compose.yml -f compose.hmm.yml -f compose.logic.yml config --format json)

pull_image() {
    local output=$1 service=$2 image=$3 built=$4 candidate=$5 digest ref repository
    if [[ $built == true ]]; then
        repository=$(printf '%s' "${GITHUB_REPOSITORY:?}" | tr '[:upper:]' '[:lower:]')
        if [[ $candidate != "ghcr.io/$repository/$image:"* ]]; then
            echo "Missing or unexpected candidate for $image: $candidate" >&2
            return 1
        fi
        digest=$(cat "${CANDIDATE_DIR:?}/$image/candidate.digest")
        if [[ ! $digest =~ ^[0-9a-f]{64}$ ]]; then
            echo "Invalid candidate digest for $image" >&2
            return 1
        fi
        ref="${candidate%:*}@sha256:$digest"
    else
        ref=$(jq -er --arg service "$service" '.services[$service].image | select(type == "string" and length > 0)' <<< "$compose")
    fi
    docker pull "$ref"
    printf '%s=%s\n' "$output" "$ref" >> "${GITHUB_ENV:?}"
}

pull_image LITE_IMAGE occulited openccu-lite "${LITE_BUILT:?}" "${LITE_CANDIDATE:-}"
pull_image LOGIC_IMAGE logic openccu-logic "${LOGIC_BUILT:?}" "${LOGIC_CANDIDATE:-}"
pull_image HMM_IMAGE hmm openccu-hmm "${HMM_BUILT:?}" "${HMM_CANDIDATE:-}"
