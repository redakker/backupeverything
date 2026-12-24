#!/usr/bin/env bash

# shellcheck source=lib/statistics.sh
source "$LIB/statistics.sh"

log() {
    local level=$1 line
    shift
    case "${LOG_LEVEL:-info}/$level" in
        info/DEBUG|warn/DEBUG|warn/INFO|error/DEBUG|error/INFO|error/WARN) return 0 ;;
    esac
    printf -v line '[%s] [%s] [%s] %s' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$level" "${JOB_NAME:-service}" "$*"
    if [[ $level == ERROR || $level == WARN ]]; then printf '%s\n' "$line" >&2; else printf '%s\n' "$line"; fi
    if [[ -n ${BACKUP_LOG_FILE:-} ]]; then
        printf '%s\n' "$line" >&7 || LOG_FAILED=true
    fi
}

make_run_id() {
    local entropy
    entropy=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n') &&
        printf '%s_%s\n' "$(date '+%Y-%m-%d_%H-%M-%S_%s%N')" "$entropy"
}

log_directory() {
    local configured
    configured=$(jq -r '.logging.directory // empty' <<< "$CONFIG") || return 1
    if [[ -z $configured ]]; then
        directory=$STATE_DIR/logs
        [[ ! -L $directory ]] || { fs_error INTERNAL_ERROR "symbolic link in state log directory: $directory"; return 1; }
    else
        directory=$(host_path "$configured")
        inspect_path "$directory" write && reject_nested_mounts "$directory" || return 1
        [[ -d $directory ]] || { fs_error DESTINATION_NOT_FOUND "configured log directory does not exist: $directory"; return 1; }
    fi
}

open_log() {
    local directory
    log_directory || return 1
    BACKUP_LOG_FILE=$directory/${JOB_NAME}_$RUN_ID.log
    if ! (set -o noclobber; : > "$BACKUP_LOG_FILE") || ! { exec 7>>"$BACKUP_LOG_FILE"; } || ! flock -n 7; then
        BACKUP_LOG_FILE=
        fs_error INTERNAL_ERROR "cannot create and lock a new run log in $directory"
        return 1
    fi
    export BACKUP_LOG_FILE
}

clean_logs() (
    local directory days cutoff item fd mtime name
    local pattern="^[A-Za-z0-9][A-Za-z0-9_-]{0,62}_${run_id_pattern}\.log$"
    days=$(jq -r '.logging.retention_days' <<< "$CONFIG") || return 1
    (( days > 0 )) || return 0
    if ! { read_mount_table && log_directory && check_mount_aliases; }; then
        log WARN "Log cleanup unavailable: ${FS_MESSAGE:-cannot read mount table}"
        return 1
    fi
    [[ -d $directory ]] || return 0
    cutoff=$(($(date +%s) - days * 86400))
    shopt -s nullglob
    for item in "$directory/"*.log; do
        name=${item##*/}
        [[ $name =~ $pattern && -f $item && ! -L $item ]] || continue
        if ! { exec {fd}<"$item"; }; then continue; fi
        if flock -n "$fd" &&
            [[ ! -L $item && $item -ef /proc/$BASHPID/fd/$fd ]] &&
            mtime=$(stat -c %Y -- "$item") && (( mtime < cutoff )); then
            rm -- "$item" || return 1
            log INFO "Expired log: $item"
        fi
        exec {fd}<&-
    done
)

record_error() {
    local code=$1 stage=$2 message=$3
    log ERROR "$code [$stage] $message"
    ERRORS=$(jq -c --arg code "$code" --arg stage "$stage" --arg message "$message" \
        '. + [{code:$code,stage:$stage,message:$message}]' <<< "$ERRORS") || return 1
}

record_fs_error() { record_error "${FS_CODE:-INTERNAL_ERROR}" "$1" "${FS_MESSAGE:-filesystem check failed}"; }

read_report() {
    local path=$STATE_DIR/jobs/$1.json
    [[ -f $path && ! -L $path ]] || return 1
    jq -ce 'select(type == "object" and has("status"))' "$path" 2>/dev/null
}

write_report() (
    local payload=$1 name=$2 temp
    temp=$(mktemp -- "$STATE_DIR/jobs/.state.XXXXXXXX") || return 1
    trap 'rm -f -- "$temp"' EXIT
    printf '%s\n' "$payload" > "$temp" && mv -fT -- "$temp" "$STATE_DIR/jobs/$name.json"
)

secret_value() {
    local mqtt=$1 key=$2 env path value=''
    env=$(jq -r --arg key "${key}_env" '.[$key] // empty' <<< "$mqtt") || return 1
    path=$(jq -r --arg key "${key}_file" '.[$key] // empty' <<< "$mqtt") || return 1
    if [[ -n $env ]]; then
        [[ -v $env ]] || return 1
        value=${!env}
    elif [[ -n $path ]]; then
        path=$(host_path "$path")
        path_without_links "$path" && [[ -f $path && -r $path ]] && lookup_mount "$path" || return 1
        IFS= read -r value < "$path" || [[ -n $value ]] || return 1
        if ! cmp -s -- "$path" <(printf '%s\n' "$value") && ! cmp -s -- "$path" <(printf '%s' "$value"); then
            return 1
        fi
    fi
    [[ -n $value && $value != *[[:cntrl:]]* ]] && printf '%s' "$value"
}

mqtt_prepare() {
    local username password key source
    options=$(jq -c '.mqtt' <<< "$CONFIG") || return 1
    seconds=$(jq -r '.timeout_seconds' <<< "$options")
    args=(-h "$(jq -r '.host' <<< "$options")" -p "$(jq -r '.port' <<< "$options")")
    if [[ $(jq -r '.tls.enabled' <<< "$options") == true ]]; then
        source=$(jq -r '.tls.ca_file // empty' <<< "$options")
        key=/etc/ssl/certs/ca-certificates.crt
        if [[ -n $source ]]; then
            key=$(host_path "$source")
            if ! path_without_links "$key" || [[ ! -f $key || ! -r $key ]] || ! lookup_mount "$key"; then
                log WARN 'MQTT CA file is unavailable'
                return 1
            fi
        fi
        args+=(--cafile "$key")
    fi
    # Mosquitto reads credentials from this private configuration file.
    # Isolate it from any ambient mosquitto_pub configuration.
    conf=$(mktemp -d) || return 1
    trap 'rm -f -- "$conf/mosquitto_pub"; rmdir -- "$conf"' EXIT
    : > "$conf/mosquitto_pub" || return 1
    if [[ $(jq -r 'has("username_env") or has("username_file")' <<< "$options") == true ]]; then
        if ! username=$(secret_value "$options" username); then
            log WARN 'MQTT username is unavailable or invalid'
            return 1
        fi
        printf '%s %s\n' '-u' "$username" >> "$conf/mosquitto_pub" || return 1
    fi
    if [[ $(jq -r 'has("password_env") or has("password_file")' <<< "$options") == true ]]; then
        if ! password=$(secret_value "$options" password); then
            log WARN 'MQTT password is unavailable or invalid'
            return 1
        fi
        printf '%s %s\n' '-P' "$password" >> "$conf/mosquitto_pub" || return 1
    fi
    export XDG_CONFIG_HOME=$conf
}

mqtt_publish() (
    local suffix=$1 payload=$2 mode=${3:-state} options conf topic seconds attempts i
    local -a args
    [[ $(jq -r '.mqtt.enabled' <<< "$CONFIG") == true ]] || return 0
    mqtt_prepare || return 1
    attempts=$(jq -r '.attempts' <<< "$options")
    topic=$(jq -r '.topic' <<< "$options")
    args+=(-q "$(jq -r '.qos' <<< "$options")" -t "$topic/$suffix" -s)
    if [[ $mode == event ]]; then
        attempts=1
        (( seconds <= 2 )) || seconds=2
    elif [[ $(jq -r '.retain' <<< "$options") == true ]]; then
        args+=(-r)
    fi
    # Keep detailed diagnostics in local reports only.
    payload=$(jq -c 'walk(if type=="object" and has("code") and has("message")
        then .message=.code else . end)' <<< "$payload") || return 1
    for ((i=1; i<=attempts; i++)); do
        if timeout --kill-after=1s "${seconds}s" mosquitto_pub "${args[@]}" <<< "$payload" >/dev/null 2>&1; then
            return 0
        fi
    done
    log WARN "MQTT publish failed for $suffix after $attempts attempt(s)"
    return 1
)

publish_duplicate() {
    local name=$1 event
    [[ $(jq -r '.mqtt.enabled' <<< "$CONFIG") == true ]] || return 0
    event=$(jq -cn --arg name "$(jq -r '.name' <<< "$CONFIG")" --arg job "$name" --arg now "$(timestamp)" '
      {name:$name,job:$job,status:"skipped",started_at:null,finished_at:$now,
       errors:[{code:"JOB_ALREADY_RUNNING",stage:"locking",message:"Job is already running or queued"}]}') || return 1
    mqtt_publish "events/$name" "$event" event
}

global_report() {
    local name report jobs='[]' names
    names=$(jq -r '.jobs[] | select(.enabled) | .name' <<< "$CONFIG") || return 1
    if [[ -n $names ]]; then
        while IFS= read -r name; do
            report=$(read_report "$name") || report=$(jq -cn --arg job "$name" \
                '{job:$job,status:"never_run",started_at:null,finished_at:null,last_success_at:null}')
            jobs=$(jq -c --argjson report "$report" '. + [$report]' <<< "$jobs") || return 1
        done <<< "$names"
    fi
    jq -cn --arg name "$(jq -r '.name' <<< "$CONFIG")" --arg at "$(timestamp)" --argjson jobs "$jobs" '
      {name:$name,updated_at:$at,jobs:$jobs,
       status:(if any($jobs[]; .status == "running") then "running"
               elif any($jobs[]; .status == "failed") then "failed"
               elif any($jobs[]; .status == "partial") then "partial"
               elif ($jobs|length) > 0 and all($jobs[]; .status == "success") then "success"
               else "pending" end)}'
}

persist_status() (
    local name=$1 payload=$2 global
    # Serialize both persistent writes and retained publications. An older
    # aggregate can never overtake a newer report from this instance.
    [[ ! -L $STATE_DIR/locks/reports.lock ]] || return 1
    exec 6>>"$STATE_DIR/locks/reports.lock" && flock 6 || return 1
    write_report "$payload" "$name" || return 1
    if [[ $(jq -r '.status' <<< "$payload") != running ]]; then
        save_statistics "$payload" || :
    fi
    if [[ $(jq -r '.mqtt.monitoring.enabled' <<< "$CONFIG") == true && -d $RUN_DIR ]]; then
        touch -- "$RUN_DIR/monitor.changed" || :
    fi
    if [[ $(jq -r '.mqtt.enabled' <<< "$CONFIG") == true ]]; then
        mqtt_publish "jobs/$name" "$payload" || :
        if global=$(global_report); then mqtt_publish status "$global" || :; fi
    fi
)

make_report() {
    local status=$1 finish=null duration=null last=$LAST_SUCCESS
    if [[ $status != running ]]; then
        finish=$(timestamp)
        duration=$((SECONDS-START_SECONDS))
        [[ $status == success ]] && last=$finish
    fi
    jq -cn --arg name "$(jq -r '.name' <<< "$CONFIG")" --arg job "$JOB_NAME" --arg status "$status" \
        --arg start "$STARTED" --arg finish "$finish" --arg last "$last" --argjson duration "$duration" \
        --argjson bytes "$ARCHIVE_BYTES" --argjson archive_seconds "$ARCHIVE_SECONDS" --argjson space "$PRIMARY_FREE" \
        --argjson direction "$(jq -c '{direction,source_connection}' <<< "$JOB")" \
        --argjson errors "$ERRORS" --argjson copies "$COPY_REPORTS" '
        $direction + {name:$name,job:$job,status:$status,started_at:$start,
         finished_at:(if $finish=="null" then null else $finish end),
         last_success_at:(if $last=="null" then null else $last end),
         duration_seconds:$duration,archive_size_bytes:$bytes,archive_duration_seconds:$archive_seconds,
         free_space_bytes:$space,errors:$errors,copies:$copies}'
}

recover_stale() (
    local job=$1 report fixed
    [[ ! -L $STATE_DIR/locks/job-$job.lock ]] || return 1
    exec 8>>"$STATE_DIR/locks/job-$job.lock" || return 1
    flock -n 8 || return 0
    report=$(read_report "$job") || return 0
    [[ $(jq -r '.status' <<< "$report") == running ]] || return 0
    fixed=$(jq -c --arg at "$(timestamp)" '
        .status="failed" | .finished_at=$at | .duration_seconds=null |
        .errors += [{code:"JOB_INTERRUPTED",stage:"recovery",message:"Prior run ended without a final status"}]' <<< "$report") ||
        return 1
    log WARN "JOB_INTERRUPTED: recovered stale running state for $job"
    persist_status "$job" "$fixed"
)
