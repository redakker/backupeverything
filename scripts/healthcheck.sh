#!/usr/bin/env bash
set -uo pipefail

SCRIPT=$(realpath -e -- "${BASH_SOURCE[0]}") || exit 1
LIB=${SCRIPT%/*}/lib
# shellcheck source=lib/filesystem.sh
source "$LIB/filesystem.sh"
# shellcheck source=lib/config.sh
source "$LIB/config.sh"

configure_runtime && scheduler_alive &&
    [[ -r $RUN_DIR/config.source && -d $STATE_DIR/locks && -d $STATE_DIR/jobs ]] &&
    jq -e '(.timezone | type=="string") and (.jobs | type=="array" and length>0)' \
        "$RUN_DIR/config.json" >/dev/null
