#!/usr/bin/env bash
set -uo pipefail
umask 077

PROGRAM=$(realpath -e -- "${BASH_SOURCE[0]}") || exit 2
LIB=${PROGRAM%/*}/lib
# shellcheck source=lib/config.sh
source "$LIB/config.sh"
# shellcheck source=lib/filesystem.sh
source "$LIB/filesystem.sh"
# shellcheck source=lib/retention.sh
source "$LIB/retention.sh"
# shellcheck source=lib/ssh.sh
source "$LIB/ssh.sh"
# shellcheck source=lib/transfer.sh
source "$LIB/transfer.sh"
# shellcheck source=lib/report.sh
source "$LIB/report.sh"
# shellcheck source=lib/job.sh
source "$LIB/job.sh"

usage() {
    cat <<'HELP'
Usage: backup [--config FILE] ACTION [--dry-run]

Actions
  --validate     Validate the configuration and all job schedules.
  --list-jobs    List jobs and their latest known execution status.
  --job NAME     Run one enabled job.
  --all          Run all enabled jobs and continue after independent failures.
  --help         Show this help.
  --version      Print the application version.

Options
  --config FILE  Override BACKUP_CONFIG (default /app/config.yaml).
  --dry-run      Preview a job or all enabled jobs without side effects.

Exit codes: 0 success, 1 failed, 2 configuration/usage, 3 partial, 4 skipped.
HELP
}

usage_error() { printf '%s\n' "$*" >&2; usage >&2; exit 2; }

list_jobs() {
    local row name previous status
    while IFS= read -r row; do
        name=$(jq -r '.name' <<< "$row")
        status=never_run
        if previous=$(read_report "$name"); then status=$(jq -r '.status' <<< "$previous"); fi
        jq -r --arg status "$status" '
          "\(.name)  enabled=\(.enabled)  schedule=\(.schedule)  status=\($status)\n" +
          "  direction: \(.direction)" + (if .source_connection then "  source_connection: \(.source_connection)" else "" end) + "\n" +
          "  sources: \([.sources[].path] | join(", "))\n  destination: \(.destination)\n" +
          "  archive: \(.archive.enabled and .archive.directory!=null)  copies: " +
          ([.copies[] | "\(.name)=\(.destination) (\(if .compress==false then "rsync" else "tar.gz" end))"] | join(", "))' <<< "$row"
    done < <(jq -c '.jobs[]' <<< "$CONFIG")
}

relay_signal() {
    local code=$1
    trap '' TERM INT
    if [[ -n $WORKER_PID ]]; then
        kill -TERM "$WORKER_PID" 2>/dev/null || :
        wait "$WORKER_PID" 2>/dev/null || :
    fi
    exit "$code"
}

run_all() {
    local mode=$1 name rc=0 result names
    names=$(jq -r '.jobs[] | select(.enabled) | .name' <<< "$CONFIG") || return 2
    [[ -n $names ]] || { log INFO 'No enabled jobs'; return 0; }
    WORKER_PID=
    trap 'relay_signal 143' TERM
    trap 'relay_signal 130' INT
    while IFS= read -r name; do
        (run_job "$name" "$mode") &
        WORKER_PID=$!
        wait "$WORKER_PID"
        result=$?
        WORKER_PID=
        case $result in
            0) ;;
            4) [[ $rc == 0 ]] && rc=4 ;;
            3) [[ $rc == 0 || $rc == 4 ]] && rc=3 ;;
            2) [[ $rc != 1 ]] && rc=2 ;;
            *) rc=1 ;;
        esac
    done <<< "$names"
    return "$rc"
}

main() {
    local action='' name='' mode=apply file=${BACKUP_CONFIG:-/app/config.yaml} explicit=false scheduled=false rc source
    while [[ $# -gt 0 ]]; do
        case $1 in
            --config)
                [[ $# -ge 2 && $explicit == false && $2 != --* ]] || usage_error 'Expected one configuration filename'
                file=$2 explicit=true
                shift ;;
            --job)
                [[ -z $action && $# -ge 2 && $2 != --* ]] || usage_error 'Expected one action and a job name'
                action=$1 name=$2
                shift ;;
            --all|--validate|--list-jobs|--help|--version|--cleanup-logs)
                [[ -z $action ]] || usage_error 'Select one action'
                action=$1 ;;
            --dry-run) [[ $mode == apply ]] || usage_error 'Duplicate --dry-run'; mode=preview ;;
            --scheduled) scheduled=true ;;
            *) usage_error "Unknown argument: $1" ;;
        esac
        shift
    done
    [[ -n $action ]] || usage_error 'Select an action'
    if [[ $mode == preview && $action != --job && $action != --all ]]; then
        usage_error '--dry-run requires --job or --all'
    fi
    case $action in
        --help) usage; return 0 ;;
        --version) printf 'backup-everything 0.1.0\n'; return 0 ;;
    esac
    configure_runtime || return 2
    CONFIG_INPUT=$(realpath -m -- "$file") || return 2
    if [[ $action != --validate ]] && { [[ $scheduled == true ]] || scheduler_alive; }; then
        source=$(cat -- "$RUN_DIR/config.source") || return 2
        if [[ $explicit == true && $CONFIG_INPUT != "$source" ]]; then
            config_error 'a different configuration cannot run alongside this scheduler'
            return 2
        fi
        CONFIG_INPUT=$source
        use_snapshot || return 2
    else
        load_config "$CONFIG_INPUT" || return 2
    fi
    check_runtime_placement || return 2
    LOG_LEVEL=$(jq -r '.logging.level' <<< "$CONFIG")
    if [[ $action == --validate ]]; then
        printf 'Configuration is valid: %s\n' "$CONFIG_INPUT"
        return 0
    fi
    if [[ $action == --list-jobs ]]; then list_jobs; return $?; fi
    check_dependencies || return 2
    case $action in
        --job)
            run_job "$name" "$mode"
            rc=$?
            if [[ $scheduled == true && $rc == 4 ]]; then return 0; fi
            return "$rc" ;;
        --all) run_all "$mode" ;;
        --cleanup-logs) clean_logs ;;
    esac
}

main "$@"
