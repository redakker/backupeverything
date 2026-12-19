#!/usr/bin/env bash
set -uo pipefail
umask 077

PROGRAM=$(realpath -e -- "${BASH_SOURCE[0]}") || exit 2
SCRIPT_DIR=${PROGRAM%/*}
LIB=$SCRIPT_DIR/lib
if [[ $# -gt 0 ]]; then
    if [[ $1 == backup ]]; then shift; exec bash "$SCRIPT_DIR/backup.sh" "$@"; fi
    if [[ $1 == --* ]]; then exec bash "$SCRIPT_DIR/backup.sh" "$@"; fi
    exec "$@"
fi

# shellcheck source=lib/filesystem.sh
source "$LIB/filesystem.sh"
# shellcheck source=lib/config.sh
source "$LIB/config.sh"
# shellcheck source=lib/report.sh
source "$LIB/report.sh"
# shellcheck source=lib/monitor.sh
source "$LIB/monitor.sh"

shell_quote() {
    local escaped=${1//\'/\'\\\'\'}
    printf "'%s'" "$escaped"
}

generate_crontab() {
    local rows name schedule program
    [[ $SCRIPT_DIR != *[[:cntrl:]]* ]] || return 2
    program=$(shell_quote "$SCRIPT_DIR/backup.sh")
    rows=$(jq -r '.jobs[] | select(.enabled) | [.name,.schedule] | @tsv' <<< "$CONFIG") || return 2
    if [[ -n $rows ]]; then
        while IFS=$'\t' read -r name schedule; do
            printf '%s exec bash %s --scheduled --job %s\n' "$schedule" "$program" "$name"
        done <<< "$rows"
    fi
    printf '0 0 * * * exec bash %s --scheduled --cleanup-logs\n' "$program"
}

# Invoked by the signal handlers until the scheduler starts.
# shellcheck disable=SC2317
startup_signal() {
    local code=$1
    trap '' TERM INT
    if [[ -n $startup_pid ]]; then
        kill -TERM "$startup_pid" 2>/dev/null || :
        wait "$startup_pid" 2>/dev/null || :
    fi
    stop_monitor
    exit "$code"
}

stop_monitor() {
    if [[ -n $monitor_pid ]]; then
        touch "$RUN_DIR/monitor.stop" || :
        kill -TERM "$monitor_pid" 2>/dev/null || :
        wait "$monitor_pid" 2>/dev/null || :
    fi
}

shutdown_service() {
    trap '' TERM INT
    kill -TERM "$scheduler_pid" 2>/dev/null || :
    wait "$scheduler_pid"
    local rc=$?
    stop_monitor
    exit "$rc"
}

configure_runtime || exit 2
CONFIG_INPUT=$(realpath -m -- "${BACKUP_CONFIG:-/app/config.yaml}") || exit 2
load_config "$CONFIG_INPUT" && check_dependencies && check_runtime_placement && initialize_state || exit 2
LOG_LEVEL=$(jq -r '.logging.level' <<< "$CONFIG")
if ! mkdir -p -- "$RUN_DIR" || [[ ! -O $RUN_DIR ]] || ! chmod 0700 -- "$RUN_DIR"; then
    config_error "cannot initialize private runtime directory $RUN_DIR"
    exit 2
fi
if [[ -L $RUN_DIR/scheduler.lock ]] || ! { exec 4>>"$RUN_DIR/scheduler.lock"; } || ! flock -n 4; then
    config_error 'another scheduler holds the runtime lock'
    exit 2
fi

rm -f -- "$RUN_DIR/scheduler.pid" || exit 2
printf '%s\n' "$CONFIG" > "$RUN_DIR/config.json" &&
    printf '%s\n' "$CONFIG_INPUT" > "$RUN_DIR/config.source" &&
    generate_crontab > "$RUN_DIR/crontab" && supercronic -test "$RUN_DIR/crontab" || exit 2

save_statistics || :
configured=$(jq -r '.jobs[].name' <<< "$CONFIG") || exit 2
while IFS= read -r name; do recover_stale "$name" || log WARN "Could not reconcile state for $name"; done <<< "$configured"
if [[ $(jq -r '.mqtt.enabled' <<< "$CONFIG") == true ]] && initial=$(global_report); then
    mqtt_publish status "$initial" || :
fi
startup=$(jq -r '.jobs[] | select(.enabled and .run_on_startup) | .name' <<< "$CONFIG") || exit 2
startup_pid='' monitor_pid=''
trap 'startup_signal 143' TERM
trap 'startup_signal 130' INT
instance=$(jq -r '.mqtt.monitoring.instance_id // empty' <<< "$CONFIG")
monitoring=$(jq -r '.mqtt.monitoring.enabled' <<< "$CONFIG")
if [[ -n $instance && $(jq -r '.mqtt.enabled' <<< "$CONFIG") == true ]] &&
   [[ $monitoring == true || ( -n $DATA_DIR && -f $DATA_DIR/topics-$instance.json ) ]]; then
    rm -f -- "$RUN_DIR/monitor.stop" || :
    monitor_loop "$instance" "$monitoring" </dev/null 4>&- &
    monitor_pid=$!
fi
if [[ -n $startup ]]; then
    while IFS= read -r name; do
        bash "$SCRIPT_DIR/backup.sh" --scheduled --job "$name" </dev/null 4>&- &
        startup_pid=$!
        wait "$startup_pid" || log WARN "Startup job $name returned a nonzero exit status"
        startup_pid=
    done <<< "$startup"
fi
log INFO "Starting Supercronic (timezone $TZ)"
if [[ -z $monitor_pid ]]; then
    printf '%s\n' "$$" > "$RUN_DIR/scheduler.pid" || exit 2
    exec supercronic -overlapping -split-logs "$RUN_DIR/crontab"
fi
supercronic -overlapping -split-logs "$RUN_DIR/crontab" &
scheduler_pid=$!
trap shutdown_service TERM INT
printf '%s\n' "$scheduler_pid" > "$RUN_DIR/scheduler.pid" || shutdown_service
wait "$scheduler_pid"
result=$?
stop_monitor
exit "$result"
