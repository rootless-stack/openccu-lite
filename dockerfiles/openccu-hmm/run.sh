#!/bin/sh
set -eu
if [ -d /opt/hmm/icu-data ]; then
    export ICU_DATA=/opt/hmm/icu-data
fi
if [ "${1:-}" = "--healthcheck" ]; then
    exec /opt/hmm/bin/node /opt/hmm/healthcheck.mjs
fi
exec /opt/hmm/bin/node /opt/hmm/launch.mjs "$@"
