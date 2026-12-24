#!/usr/bin/env bash

discard_partial() {
    if [[ -n ${TEMP_FILE:-} && -f $TEMP_FILE && ! -L $TEMP_FILE ]] && path_without_links "$TEMP_FILE"; then
        rm -f -- "$TEMP_FILE" || log WARN "Could not remove temporary file: $TEMP_FILE"
    fi
    TEMP_FILE=
}

discard_pull() {
    [[ -n ${PULL_STAGE:-} ]] || return 0
    [[ ${PULL_STAGE%/*} == "$MIRROR" && ${PULL_STAGE##*/} == .pull.?????????? ]] &&
        path_without_links "$PULL_STAGE" && inspect_path "$MIRROR" write && mount_guard "$JOB" &&
        read_mount_table && reject_nested_mounts "$MIRROR" &&
        rm -rf --one-file-system -- "$PULL_STAGE" || return 1
    PULL_STAGE=
}

discard_staging() {
    discard_partial
    discard_pull || log WARN "Could not remove temporary pull directory: $PULL_STAGE"
    [[ -n ${TEMP_ARCHIVE_DIR:-} ]] || return 0
    if path_without_links "$TEMP_ARCHIVE_DIR" &&
        rm -f -- "$TEMP_ARCHIVE_DIR/$ARCHIVE_NAME" &&
        rmdir -- "$TEMP_ARCHIVE_DIR"; then
        TEMP_ARCHIVE_DIR=
    else
        log WARN "Could not remove temporary archive directory: $TEMP_ARCHIVE_DIR"
    fi
}

job_exit() {
    local rc=$?
    discard_staging
    if [[ ${REPORT_OPEN:-false} == true ]]; then
        record_error INTERNAL_ERROR execution "job exited before finalizing a status (exit $rc)"
        report_final failed || :
    fi
    return "$rc"
}

interrupt_job() {
    local rc=$1
    INTERRUPT_CODE=$rc
    trap '' TERM INT
    if [[ -n ${CHILD_PID:-} ]]; then
        # A managed session also contains subprocess groups created by timeout.
        pkill -TERM -s "$CHILD_PID" 2>/dev/null || kill -TERM "$CHILD_PID" 2>/dev/null || :
        sleep 1
        pkill -KILL -s "$CHILD_PID" 2>/dev/null || :
        wait "$CHILD_PID" 2>/dev/null || :
        CHILD_PID=
    fi
    record_error JOB_INTERRUPTED execution 'backup interrupted by a signal'
    discard_staging
    if [[ $REPORT_OPEN == true ]]; then report_final failed || :; fi
    exit "$rc"
}

report_final() {
    local status=$1 payload
    REPORT_OPEN=false
    if ! payload=$(make_report "$status") || ! persist_status "$JOB_NAME" "$payload"; then
        record_error INTERNAL_ERROR state 'could not persist final job status'
        if payload=$(make_report failed); then
            save_statistics "$payload" || :
            mqtt_publish "jobs/$JOB_NAME" "$payload" || :
        fi
        return 1
    fi
}

validate_primary() {
    local reserve extra=${1:-0}
    reserve=$(jq -r '.sync.min_free_space_mb' <<< "$JOB")
    FREE_MEASURED=null
    if ! check_destination "$MIRROR" "$JOB" "$reserve" "$extra"; then
        [[ $FREE_MEASURED == null ]] || PRIMARY_FREE=$FREE_MEASURED
        record_fs_error sync
        return 1
    fi
    PRIMARY_FREE=$FREE_MEASURED
    log INFO "Primary destination validated: $MIRROR"
}

read_job_mounts() {
    FS_CODE=INTERNAL_ERROR FS_MESSAGE='cannot read Linux mount table'
    if ! read_mount_table || ! check_mount_aliases; then
        record_fs_error mounts
        return 1
    fi
}

copy_report() {
    local name=$1 status=$2
    COPY_REPORTS=$(jq -c --arg name "$name" --arg status "$status" \
        '. + [{name:$name,status:$status}]' <<< "$COPY_REPORTS") || return 1
}

retention_for() {
    local destination=$1 options=$2 stage=$3 keep
    keep=$(jq -r '.retention_count' <<< "$options")
    (( keep > 0 )) || return 0
    if [[ $destination == /* ]]; then
        if inspect_path "$destination" write && mount_guard "$options" &&
            reject_nested_mounts "$destination" &&
            prune_archives "$destination" "$JOB_NAME" "$keep"; then return 0; fi
    else
        COPY_STAGE=$stage prepare_copy_ssh "$options" "$destination" || return 1
        if remote_command prune "$keep"; then return 0; fi
    fi
    record_error RETENTION_FAILED "$stage" "could not apply archive retention at $destination"
    return 1
}

transfer_copies() {
    local copy name destination copied reserve compress rc=0
    while IFS= read -r copy; do
        name=$(jq -r '.name' <<< "$copy")
        destination=$(jq -r '.destination' <<< "$copy")
        COPY_STAGE="copies/$name"
        reserve=$(jq -r '.min_free_space_mb' <<< "$copy")
        compress=$(jq -r '.compress' <<< "$copy")
        copied=false
        if [[ $compress == false ]]; then
            log INFO "Syncing mirror entries to $name ($destination)"
            copy_remote_files "$copy" "$destination" "$reserve" && copied=true
        elif [[ $ARCHIVE_BYTES == null ]]; then
            record_error COPY_FAILED "$COPY_STAGE" "no verified archive available for $name"
        else
            log INFO "Copying verified archive to $name ($destination)"
            if [[ $destination == /* ]]; then
                copy_local "$(host_path "$destination")" "$copy" "$reserve" && copied=true
            else
                copy_remote "$copy" "$destination" "$reserve" && copied=true
            fi
        fi
        if [[ $copied == true ]]; then
            [[ $compress == false ]] || SUCCESSFUL_COPIES+=("$copy")
            copy_report "$name" success
        else
            copy_report "$name" failed
            rc=1
        fi
    done < <(jq -c '.copies[]' <<< "$JOB")
    return "$rc"
}

apply_retention() {
    local copy name destination rc=0
    if [[ -n $ARCHIVE_DIR ]]; then
        retention_for "$ARCHIVE_DIR" "$(jq -c '.archive' <<< "$JOB")" archive || rc=1
    fi
    for copy in "${SUCCESSFUL_COPIES[@]}"; do
        name=$(jq -r '.name' <<< "$copy")
        destination=$(jq -r '.destination' <<< "$copy")
        [[ $destination == /* ]] && destination=$(host_path "$destination")
        if ! retention_for "$destination" "$copy" "copies/$name"; then
            COPY_REPORTS=$(jq -c --arg name "$name" 'map(if .name == $name then .status="retention_failed" else . end)' \
                <<< "$COPY_REPORTS") || return 1
            rc=1
        fi
    done
    return "$rc"
}

execute_backup() {
    read_job_mounts && validate_primary || return 1
    if [[ $DIRECTION == pull ]]; then
        prepare_ssh "$JOB" || { record_error REMOTE_UNREACHABLE sources "$SSH_ERROR"; return 1; }
        # A pre-command may create the directory. Test login first, then
        # validate the actual sources after the commands have run.
        if jq -e '.pre_commands | length>0' <<< "$JOB" >/dev/null; then
            check_ssh_source || { record_fs_error sources; return 1; }
        fi
    fi
    run_hooks pre || return 1
    # Hooks can create source dumps or change mounts. Inspect every source before any rsync.
    read_job_mounts && validate_primary || return 1
    validate_sources || { record_fs_error sources; return 1; }
    prepare_destination "$MIRROR" "$JOB" || { record_fs_error sync; return 1; }
    sync_sources apply || return 1
    if [[ -n $ARCHIVE_DIR ]]; then
        create_archive || return 1
    elif [[ $TEMP_ARCHIVE == true ]]; then
        # A staging failure affects archive copies only. Plain SSH copies can still run.
        create_archive || discard_partial
    fi
    transfer_copies || :
    discard_staging
    run_hooks post || return 1
    if [[ $DIRECTION == pull && ( $ERRORS != '[]' || $LOG_FAILED == true ) ]]; then
        log WARN 'Skipping retention after incomplete pull'
        return 0
    fi
    read_job_mounts || return 1
    apply_retention || :
}

preview_retention() {
    local directory=$1 options=$2 stage=$3 keep
    keep=$(jq -r '.retention_count' <<< "$options")
    if (( keep == 0 )); then log INFO "Would keep all archives in $directory"; return 0; fi
    log INFO "After success, would keep $keep archives for $JOB_NAME in $directory"
    if [[ -d $directory ]]; then
        prune_archives "$directory" "$JOB_NAME" "$keep" preview ||
            { record_error RETENTION_FAILED "$stage" "cannot preview retention in $directory"; return 1; }
    fi
}

preview_job() {
    local ok=0 archive copy destination name
    local LOG_LEVEL=info
    jq --arg name "$JOB_NAME" 'del(.paths,.ssh_connections,.mqtt) | .jobs |= map(select(.name==$name) | del(.source_host)) |
        walk(if type == "object" then
            (if has("command") then .command="<redacted>" else . end) |
            (if has("sentinel") then .sentinel.value="<redacted>" else . end)
        else . end)' <<< "$CONFIG" || return 2
    log INFO 'Dry run: hooks, writes, retention deletions, MQTT and state updates are disabled'
    log INFO 'Results are estimates. Skipped pre-commands may normally create or change sources.'
    log INFO "Plan: direction=$DIRECTION${SOURCE_CONNECTION:+ source_connection=$SOURCE_CONNECTION}, local mirror=$MIRROR"
    run_hooks pre preview && run_hooks post preview || return 1
    read_job_mounts && validate_primary || return 1
    if validate_sources preview; then sync_sources preview || ok=1; else record_fs_error sources; ok=1; fi
    if [[ -n $ARCHIVE_DIR ]]; then
        archive=$(jq -c '.archive' <<< "$JOB")
        log INFO "Would create, verify and finalize a tar.gz archive in $ARCHIVE_DIR"
        if check_destination "$ARCHIVE_DIR" "$archive" "$(jq -r '.min_free_space_mb' <<< "$archive")"; then
            preview_retention "$ARCHIVE_DIR" "$archive" archive || ok=1
        else
            record_fs_error archive
            ok=1
        fi
    elif [[ $TEMP_ARCHIVE == true ]]; then
        log INFO "Would create and verify one temporary tar.gz in $TEMP_ROOT and remove it after copying"
        check_temp_storage || { record_fs_error archive; ok=1; }
    else
        log INFO 'No primary archive or archive retention planned'
    fi
    while IFS= read -r copy; do
        name=$(jq -r '.name' <<< "$copy")
        destination=$(jq -r '.destination' <<< "$copy")
        if [[ $destination == /* ]]; then
            destination=$(host_path "$destination")
            log INFO "Would copy the new archive to $destination (size not yet known)"
            if check_destination "$destination" "$copy" "$(jq -r '.min_free_space_mb' <<< "$copy")"; then
                preview_retention "$destination" "$copy" "copies/$name" || ok=1
            else
                record_fs_error "copies/$name"
                ok=1
            fi
        elif [[ $(jq -r '.compress' <<< "$copy") == false ]]; then
            log INFO "Would rsync mirror entries to $destination over SSH (per-source delete=$(jq -r '.sync.delete' <<< "$JOB")). Remote checks deferred"
        else
            log INFO "Would transfer a verified archive to $destination over SSH and apply remote retention. Remote checks deferred"
        fi
    done < <(jq -c '.copies[]' <<< "$JOB")
    return "$ok"
}

run_job() {
    local name=$1 mode=$2 payload previous status rc lock_mode=-x
    JOB_NAME=$name
    JOB=$(jq -ce --arg name "$name" '.jobs[] | select(.name==$name)' <<< "$CONFIG") ||
        { config_error "unknown job: $name"; return 2; }
    if [[ $(jq -r '.enabled' <<< "$JOB") == false ]]; then
        log WARN 'skipped: job is disabled'
        return 4
    fi
    ERRORS='[]' COPY_REPORTS='[]' SUCCESSFUL_COPIES=()
    MIRROR=$(host_path "$(jq -r '.destination' <<< "$JOB")")
    DIRECTION=$(jq -er '.direction | select(IN("pull","local","push"))' <<< "$JOB") ||
        { config_error "invalid backup direction for $name"; return 2; }
    SOURCE_CONNECTION=$(jq -r '.source_connection // empty' <<< "$JOB")
    SOURCE_CONNECT_TIMEOUT=$(jq -r '.connect_timeout_seconds // empty' <<< "$JOB")
    SOURCE_HOST=$(jq -r '.source_host // empty' <<< "$JOB")
    PULL_STAGE= ARCHIVE_DIR= TEMP_ARCHIVE_DIR= TEMP_ARCHIVE=false TEMP_ROOT=/tmp
    if jq -e '.archive.enabled and .archive.directory' <<< "$JOB" >/dev/null; then
        ARCHIVE_DIR=$(host_path "$(jq -r '.archive.directory' <<< "$JOB")")
    elif jq -e 'any(.copies[]; .compress != false)' <<< "$JOB" >/dev/null; then
        TEMP_ARCHIVE=true
        [[ -n $HOST_ROOT ]] || TEMP_ROOT=${TMPDIR:-/tmp}
    fi
    BACKUP_LOG_FILE='' LOG_FAILED=false TEMP_FILE='' CHILD_PID='' REPORT_OPEN=false
    ARCHIVE_BYTES=null ARCHIVE_SECONDS=null PRIMARY_FREE=null
    TRANSFER_BYTES=null TRANSFER_FILES=null INTERRUPT_CODE=null
    [[ $mode == preview ]] && { preview_job; return $?; }

    initialize_state || return 2
    trap job_exit EXIT
    trap 'interrupt_job 143' TERM
    trap 'interrupt_job 130' INT
    [[ ! -L $STATE_DIR/locks/job-$name.lock ]] || return 2
    exec 8>>"$STATE_DIR/locks/job-$name.lock" || return 2
    if ! flock -n 8; then
        log WARN 'JOB_ALREADY_RUNNING: skipped because the job is running or queued'
        publish_duplicate "$name" || :
        return 4
    fi
    [[ ! -L $STATE_DIR/locks/execution.lock ]] || return 2
    exec 9>>"$STATE_DIR/locks/execution.lock" || return 2
    [[ $(jq -r '.scheduler.parallel_jobs' <<< "$CONFIG") == true ]] && lock_mode=-s
    log DEBUG 'Waiting for the global backup lock'
    while true; do
        flock "$lock_mode" -w 1 -E 100 9
        case $? in
            0) break ;;
            100) ;;
            *) return 2 ;;
        esac
    done

    STARTED=$(timestamp) || return 2
    RUN_ID=$(make_run_id) || return 2
    ARCHIVE_NAME=${JOB_NAME}_$RUN_ID.tar.gz
    START_SECONDS=$SECONDS
    LAST_SUCCESS=null
    if previous=$(read_report "$name"); then LAST_SUCCESS=$(jq -r '.last_success_at // "null"' <<< "$previous"); fi
    if ! read_job_mounts; then
        report_final failed || :
        return 1
    fi
    if ! open_log; then
        record_fs_error logging
        report_final failed || :
        return 1
    fi
    log INFO "Backup started: direction=$DIRECTION${SOURCE_CONNECTION:+ source_connection=$SOURCE_CONNECTION}"
    if ! payload=$(make_report running) || ! persist_status "$name" "$payload"; then
        record_error INTERNAL_ERROR state 'could not persist running status'
        report_final failed || :
        return 1
    fi
    REPORT_OPEN=true
    if execute_backup && [[ $LOG_FAILED == false ]]; then
        if [[ $ERRORS == '[]' ]]; then status=success rc=0; else status=partial rc=3; fi
    else
        if [[ $LOG_FAILED == true ]]; then record_error INTERNAL_ERROR logging 'a write to the run log failed'; fi
        status=failed rc=1
    fi
    discard_staging
    if ! report_final "$status"; then status=failed rc=1; fi
    if [[ $status == success ]]; then
        log INFO "Backup completed: $status ($((SECONDS-START_SECONDS))s)"
    else
        log WARN "Backup completed: $status ($((SECONDS-START_SECONDS))s)"
    fi
    return "$rc"
}
