#!/usr/bin/env bash

config_error() { printf 'CONFIG_INVALID: %s\n' "$*" >&2; }

valid_timezone() {
    [[ $1 =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ &&
       -f /usr/share/zoneinfo/$1 && $1 != posix/* && $1 != right/* && $1 != localtime ]]
}

valid_schedule() {
    supercronic -test /dev/stdin <<< "$1 true" >/dev/null 2>&1
}

decode_config() {
    yq -N -o=json -I=0 '{"data": ., "keys": [.. | select(tag == "!!map") | keys]}' -- "$1" |
        jq -c '(first(.keys[] | group_by(.)[] | select(length > 1) | .[0]) // null) as $duplicate |
            if $duplicate != null then error("duplicate YAML key: " + ($duplicate|tostring)) else .data end'
}

load_config() {
    local file=$1 json rows name schedule tool target
    for tool in yq jq supercronic; do
        command -v "$tool" >/dev/null || { config_error "required executable is missing: $tool"; return 2; }
    done
    [[ -f $file && -r $file ]] || { config_error "cannot read $file"; return 2; }
    json=$(decode_config "$file") ||
        { config_error "invalid YAML in $file"; return 2; }
    CONFIG=$(jq -ces --arg tz "${TZ:-}" -f "$LIB/config.jq" <<< "$json") ||
        { config_error "validation failed for $file"; return 2; }
    jq -r '.mqtt | (.monitoring_warning,.discovery_warning) | select(.) | "[WARN] Optional feature disabled: " + .' <<< "$CONFIG" >&2
    target=$(jq -r '.timezone' <<< "$CONFIG") || return 2
    valid_timezone "$target" ||
        { config_error "timezone: unknown IANA timezone $target"; return 2; }
    export TZ=$target
    rows=$(jq -r '.jobs[] | [.name,.schedule] | @tsv' <<< "$CONFIG") || return 2
    while IFS=$'\t' read -r name schedule; do
        if ! valid_schedule "$schedule"; then
            config_error "jobs[$name].schedule: invalid cron expression '$schedule'"
            return 2
        fi
    done <<< "$rows"
}

check_dependencies() {
    local tool
    for tool in rsync tar gzip ssh findmnt flock realpath timeout setsid pkill df stat mktemp sha256sum; do
        command -v "$tool" >/dev/null || { config_error "required executable is missing: $tool"; return 2; }
    done
    if [[ $(jq -r '.mqtt.enabled' <<< "$CONFIG") == true ]] && ! command -v mosquitto_pub >/dev/null; then
        printf '[WARN] MQTT unavailable: missing mosquitto_pub\n' >&2
    fi
}

use_snapshot() {
    CONFIG=$(jq -ce 'select(.jobs | type == "array")' "$RUN_DIR/config.json") ||
        { config_error "cannot read validated configuration snapshot"; return 2; }
    export TZ
    TZ=$(jq -r '.timezone' <<< "$CONFIG")
}

configure_runtime() {
    local tool
    for tool in jq realpath; do
        command -v "$tool" >/dev/null || { config_error "required executable is missing: $tool"; return 2; }
    done
    # An explicitly empty HOST_ROOT means native Linux paths.
    HOST_ROOT=${HOST_ROOT-/host}
    if [[ $HOST_ROOT == / ]]; then
        config_error 'set HOST_ROOT to an empty string for native Linux paths'
        return 2
    fi
    HOST_ROOT=${HOST_ROOT%/}
    STATE_DIR=${BACKUP_STATE_DIR:-/app/state}
    DATA_DIR=/data
    if [[ -z $HOST_ROOT ]]; then DATA_DIR=$STATE_DIR/data; fi
    RUN_DIR=${BACKUP_RUN_DIR:-/app/run}
    if [[ -n $HOST_ROOT && $HOST_ROOT != /* ]]; then
        config_error 'HOST_ROOT must be empty or an absolute directory other than /'
        return 2
    fi
    local path
    for path in "${HOST_ROOT:-/}" "$STATE_DIR" "$RUN_DIR"; do
        if [[ $path != /* || $(realpath -ms -- "$path") != "$path" ||
            $(realpath -m -- "$path") != "$path" ]]; then
            config_error "runtime path must be canonical and contain no symlinks: $path"
            return 2
        fi
    done
    if [[ $STATE_DIR == / || $RUN_DIR == / ]] ||
        path_overlap "$STATE_DIR" "$RUN_DIR" ||
        { [[ -n $HOST_ROOT ]] && { path_overlap "$STATE_DIR" "$HOST_ROOT" || path_overlap "$RUN_DIR" "$HOST_ROOT"; }; }; then
        config_error 'state, scheduler runtime and HOST_ROOT must use separate directories'
        return 2
    fi
}

initialize_state() {
    local dir
    for dir in "$STATE_DIR" "$STATE_DIR/locks" "$STATE_DIR/jobs" "$STATE_DIR/logs"; do
        if [[ -L $dir ]] || ! mkdir -p -- "$dir" || [[ ! -O $dir || ! -w $dir ]] || ! chmod 0700 -- "$dir"; then
            config_error "cannot initialize private state directory $dir"
            return 2
        fi
    done
}

check_runtime_placement() {
    local paths path mapped protected identity protected_identity inputs
    paths=$(jq -r '.paths[].path | select(startswith("/"))' <<< "$CONFIG") || return 2
    for protected in "$CONFIG_INPUT" "$RUN_DIR" "$STATE_DIR" "$DATA_DIR/ssh"; do
        inputs=$paths
        if [[ $protected == "$DATA_DIR/ssh" ]]; then
            # Also keep MQTT file references out of key storage, including bind aliases.
            inputs=$(jq -r '(.paths[].path | select(startswith("/"))),
                (.mqtt | .username_file,.password_file,.tls.ca_file | select(.))' <<< "$CONFIG") || return 2
        fi
        protected_identity=$(HOST_ROOT='' mount_identity "$protected") || protected_identity=
        while IFS= read -r path; do
            mapped=$(host_path "$path")
            if path_overlap "$mapped" "$protected"; then
                config_error "backup path $path overlaps protected application path $protected"
                return 2
            fi
            [[ -n $protected_identity ]] || continue
            identity=$(mount_identity "$mapped") || continue
            if [[ ${identity%%$'\t'*} == "${protected_identity%%$'\t'*}" ]] &&
                path_overlap "${identity#*$'\t'}" "${protected_identity#*$'\t'}"; then
                config_error "backup path $path aliases protected application path $protected"
                return 2
            fi
        done <<< "$inputs"
    done
    # A data bind inside the selected host tree must never turn a source
    # into a write target. Disable telemetry storage alone on conflict.
    if [[ -n $HOST_ROOT ]]; then
        protected_identity=$(HOST_ROOT='' mount_identity "$DATA_DIR") || DATA_DIR=
        while [[ -n $DATA_DIR ]] && IFS= read -r path; do
            mapped=$(host_path "$path")
            identity=$(mount_identity "$mapped") || continue
            if [[ ${identity%%$'\t'*} == "${protected_identity%%$'\t'*}" ]] &&
                path_overlap "${identity#*$'\t'}" "${protected_identity#*$'\t'}"; then
                DATA_DIR=
            fi
        done <<< "$paths"
    fi
}

scheduler_alive() {
    local pid process
    [[ -f $RUN_DIR/scheduler.pid && -f $RUN_DIR/config.json && -s $RUN_DIR/crontab ]] || return 1
    read -r pid < "$RUN_DIR/scheduler.pid" || return 1
    [[ $pid =~ ^[1-9][0-9]*$ && $pid != "$$" ]] || return 1
    kill -0 "$pid" 2>/dev/null && read -r process < "/proc/$pid/comm" && [[ $process == supercronic ]]
}
