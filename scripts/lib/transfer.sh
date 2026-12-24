#!/usr/bin/env bash

run_child() {
    local rc
    exec 5<&0 || return 1
    # Keep locks in a supervisor until the operation exits, even if the caller is killed.
    # shellcheck disable=SC2016
    (exec setsid --wait bash -c '"$@" 7>&- 8>&- 9>&-; exit $?' _ "$@" 0<&5 5<&-) &
    CHILD_PID=$!
    exec 5<&-
    wait "$CHILD_PID"
    rc=$?
    CHILD_PID=
    return "$rc"
}

run_logged() {
    if [[ -n ${BACKUP_LOG_FILE:-} ]]; then
        # shellcheck disable=SC2016
        run_child bash -o pipefail -c '"$@" 2>&1 | tee -a -- "$BACKUP_LOG_FILE"' _ "$@"
    else
        run_child "$@"
    fi
}

run_hooks() {
    local stage=$1 mode=${2:-apply} hooks hook line command limit continuation rc code index=0 had_failure=false
    local side remote endpoint destination location
    hooks=$(jq -c --arg stage "${stage}_commands" '.[$stage][]' <<< "$JOB") || return 1
    [[ -n $hooks ]] || return 0
    while IFS= read -r hook; do
        index=$((index+1))
        side=$(jq -er '.run_on // "local"' <<< "$hook") || return 1
        remote=false
        location="$side (local)"
        [[ $side != local ]] || location='local runtime'
        case $DIRECTION/$side in
            pull/source)
                remote=true
                location="source (SSH $SOURCE_CONNECTION)" ;;
            push/destination)
                remote=true
                endpoint=$(jq -c '.copies[] | select(.destination | startswith("/") | not)' <<< "$JOB")
                destination=$(jq -r '.destination' <<< "$endpoint")
                location="destination (SSH ${destination%%:/*})" ;;
        esac
        if [[ $mode == preview ]]; then
            log INFO "Would run $stage-command $index on $location"
            continue
        fi
        # Preserve multiline content and trailing newlines without exposing command text in logs.
        IFS= read -r -d '' command < <(jq -jr '.command, "\u0000"' <<< "$hook")
        limit=$(jq -r '.timeout_seconds' <<< "$hook")
        continuation=$(jq -r '.continue_on_error' <<< "$hook")
        log INFO "Running $stage-command $index on $location (timeout ${limit}s)"
        if [[ $remote == false ]]; then
            run_logged timeout --kill-after=5s "${limit}s" bash -c "$command" </dev/null
            rc=$?
        else
            if [[ $side == destination ]] && ! prepare_ssh "$endpoint" "$destination"; then
                record_error "${stage^^}_COMMAND_FAILED" "$stage" "$SSH_ERROR"
                had_failure=true
                [[ $continuation == true ]] && continue
                return 1
            fi
            # Keep remote command text off the SSH command line and suppress
            # application output, including any secrets printed on stderr.
            run_child timeout --kill-after=5s "${limit}s" ssh "${SSH_FLAGS[@]}" -- "$SSH_HOST" sh -s \
                <<< "$command" >/dev/null 2>&1
            rc=$?
        fi
        if (( rc != 0 )); then
            if (( rc == 124 || rc == 137 )); then
                code=COMMAND_TIMEOUT
                line="$stage-command $index exceeded its time limit or was killed (exit $rc)"
            elif [[ $remote == true && $rc == 255 ]]; then
                code=REMOTE_UNREACHABLE
                line="$stage-command $index failed over SSH (exit 255). Check connectivity, host key and authentication."
            else
                code=${stage^^}_COMMAND_FAILED
                line="$stage-command $index returned exit $rc"
            fi
            record_error "$code" "$stage" "$line on $location"
            had_failure=true
            [[ $continuation == true ]] || return 1
        fi
    done <<< "$hooks"
    # Continued pre-command failures remain visible as partial results. A failed
    # post-command is required to affect the job even when later hooks can run.
    [[ $had_failure == false || $stage == pre ]]
}

# Use the child supervisor for probes too. Classify client errors without
# including server-controlled diagnostics in reports or the run log.
check_ssh_source() {
    local path=${1:-} command=true rc diagnostic=''
    [[ -z $path ]] || command=$SSH_SOURCE_CHECK
    TEMP_FILE=$(mktemp -- "$STATE_DIR/.ssh-check.XXXXXXXX") ||
        { fs_error INTERNAL_ERROR 'Cannot stage SSH diagnostics'; return 1; }
    run_child timeout --kill-after=5s "$((SOURCE_CONNECT_TIMEOUT+10))s" \
        ssh "${SSH_FLAGS[@]}" -- "$SSH_HOST" "$command" <<< "$path" > "$TEMP_FILE" 2>&1
    rc=$?
    if (( rc != 0 )); then diagnostic=$(tail -c 8192 -- "$TEMP_FILE"); fi
    discard_partial
    if (( rc != 0 )); then
        ssh_failure "$SOURCE_CONNECTION" "$rc" "$diagnostic"
        [[ $SSH_FAILURE_CODE != COPY_FAILED ]] || SSH_FAILURE_CODE=REMOTE_UNREACHABLE
        fs_error "$SSH_FAILURE_CODE" "$SSH_ERROR${path:+ Path: $path}"
        return 1
    fi
}

validate_sources() {
    local source path target index rows mode=${1:-apply}
    local -a definitions
    rows=$(jq -ce '.sources[]' <<< "$JOB") ||
        { fs_error SOURCE_NOT_FOUND 'cannot read source list'; return 1; }
    mapfile -t definitions <<< "$rows"
    SOURCE_PATHS=()
    TARGET_PATHS=()
    SOURCE_TYPES=()
    for index in "${!definitions[@]}"; do
        source=${definitions[index]}
        if ! path=$(jq -er '.path' <<< "$source") || ! target=$(jq -er '.target' <<< "$source") ||
            [[ $path != /* || $path == / || -z $target || $target == /* ]]; then
            fs_error SOURCE_NOT_FOUND 'missing source or mirror subtree'
            return 1
        fi
        if [[ $DIRECTION == pull ]]; then
            [[ $mode == preview ]] || check_ssh_source "$path" || return 1
            SOURCE_TYPES+=(dir)
        else
            path=$(host_path "$path")
            inspect_path "$path" source && mount_guard "$source" && reject_nested_mounts "$path" || return 1
            if [[ -d $path ]]; then SOURCE_TYPES+=(dir); else SOURCE_TYPES+=(file); fi
        fi
        SOURCE_PATHS+=("$path")
        TARGET_PATHS+=("$MIRROR/$target")
        if [[ $DIRECTION == pull && $mode == preview ]]; then
            log INFO "SSH source checks deferred: $SOURCE_CONNECTION:$path"
        else
            log INFO "Source validated: $path -> ${TARGET_PATHS[index]}"
        fi
    done
}

check_sync_target() {
    local target=$1 kind=$2
    path_without_links "$target" ||
        { fs_error DESTINATION_NOT_WRITABLE "symbolic link in mirror target: $target"; return 1; }
    if [[ -e $target ]] &&
        { { [[ $kind == dir ]] && [[ ! -d $target ]]; } ||
          { [[ $kind == file ]] && [[ ! -f $target ]]; }; }; then
        fs_error DESTINATION_NOT_WRITABLE "source and mirror target have different types: $target"
        return 1
    fi
    inspect_path "${target%/*}" write && reject_nested_mounts "$target"
}

rsync_options() {
    local pattern
    RSYNC_FLAGS=(-a --numeric-ids --no-devices --no-specials --stats --itemize-changes)
    DIRECTORY_FLAGS=()
    [[ $(jq -r '.sync.hardlinks' <<< "$JOB") == true ]] && RSYNC_FLAGS+=(-H)
    [[ $(jq -r '.sync.acls' <<< "$JOB") == true ]] && RSYNC_FLAGS+=(-A)
    [[ $(jq -r '.sync.xattrs' <<< "$JOB") == true ]] && RSYNC_FLAGS+=(-X)
    [[ $(jq -r '.sync.delete' <<< "$JOB") == true ]] && DIRECTORY_FLAGS+=(--delete-delay)
    while IFS= read -r pattern; do
        [[ -n $pattern ]] && DIRECTORY_FLAGS+=("--exclude=$pattern")
    done < <(jq -r '.exclude[]' <<< "$JOB")
}

# Receive into a fresh private tree. A read-only basis for unchanged files
# keeps the network transfer incremental. Never delete on the sending side.
receive_source() {
    local index=$1 source=$2 target=$3 rc
    local -a basis=()
    check_sync_target "$target" dir || { record_fs_error sync; return 1; }
    [[ ! -d $target ]] || basis+=("--link-dest=$target")
    make_mirror_directory "$PULL_STAGE/$index" || { record_fs_error sync; return 1; }
    # Keep the rsync footer for statistics, but discard remote stderr (SSH banners,
    # identity paths and arbitrary server diagnostics). The preflight classifies SSH errors.
    # shellcheck disable=SC2016
    run_logged bash -c 'exec "$@" 2>/dev/null' _ timeout --kill-after=5s "${TRANSFER_LIMIT}s" \
        rsync "${RSYNC_FLAGS[@]}" "${DIRECTORY_FLAGS[@]}" "${basis[@]}" --protect-args \
        -e "$SSH_RSH" -- "$SOURCE_HOST:$source/" "$PULL_STAGE/$index/"
    rc=$?
    if (( rc == 124 || rc == 137 || rc == 255 )); then
        record_error REMOTE_UNREACHABLE sync "SSH transfer from $SOURCE_CONNECTION failed or timed out (exit $rc)"
        return 1
    elif (( rc != 0 )); then
        record_error RSYNC_FAILED sync "incomplete rsync from $SOURCE_CONNECTION:$source (exit $rc)"
        return 1
    fi
}

# Apply the same exclusions, metadata and scoped opt-in deletion as a native
# mirror. Only enter this phase after every remote transfer has succeeded.
publish_pull() {
    local index extra=$TRANSFER_BYTES
    # Changed data may occupy both staging and mirror space during publication.
    # Retain the usual reserve check if this rsync version has no usable stats.
    [[ $extra != null ]] || extra=0
    read_job_mounts && validate_primary "$extra" || return 1
    RSYNC_FLAGS+=(--delay-updates)
    for index in "${!TARGET_PATHS[@]}"; do
        sync_local_source apply "$index" "$PULL_STAGE/$index" "${TARGET_PATHS[index]}" dir || return 1
    done
    discard_pull || { record_error INTERNAL_ERROR sync 'could not remove local pull staging'; return 1; }
}

sync_local_source() {
    local mode=$1 index=$2 source=$3 target=$4 kind=$5 rc
    local -a scoped=()
    # Revalidate just before writing, especially after any earlier source transfer.
    if ! { inspect_path "$source" source && mount_guard "$(jq -c ".sources[$index]" <<< "$JOB")" &&
        check_sync_target "$target" "$kind"; }; then
        record_fs_error sync
        return 1
    fi
    if [[ $kind == dir ]]; then
        scoped=("${DIRECTORY_FLAGS[@]}")
    fi
    log INFO "Rsync $mode: $source -> $target"
    if [[ $mode == preview && ! -d ${target%/*} ]]; then
        log INFO "Rsync cannot preview this transfer or deletions because the destination parent is absent"
        return 0
    fi
    if [[ $mode == apply ]]; then
        if [[ $kind == dir ]]; then
            make_mirror_directory "$target" || { record_fs_error sync; return 1; }
        else
            make_mirror_directory "${target%/*}" || { record_fs_error sync; return 1; }
        fi
    fi
    [[ $kind == dir ]] && { source+=/; target+=/; }
    run_logged rsync "${RSYNC_FLAGS[@]}" "${scoped[@]}" -- "$source" "$target"
    rc=$?
    if (( rc != 0 )); then
        case $rc in
            23) record_error RSYNC_FAILED sync "rsync transferred only part of $source (exit 23)" ;;
            24) record_error RSYNC_FAILED sync "source files vanished during rsync of $source (exit 24)" ;;
            *) record_error RSYNC_FAILED sync "rsync failed for $source (exit $rc)" ;;
        esac
        return 1
    fi
}

sync_sources() {
    local mode=$1 index source target kind
    local totals files bytes file_sum=0 byte_sum=0 measured=true
    rsync_options
    [[ $mode == preview ]] && RSYNC_FLAGS+=(--dry-run)
    for index in "${!SOURCE_PATHS[@]}"; do
        check_sync_target "${TARGET_PATHS[index]}" "${SOURCE_TYPES[index]}" ||
            { record_fs_error sync; return 1; }
    done
    if [[ $DIRECTION == pull && $mode == apply ]]; then
        PULL_STAGE=$(mktemp -d -- "$MIRROR/.pull.XXXXXXXXXX") ||
            { record_error RSYNC_FAILED sync 'cannot create private pull staging directory'; return 1; }
    fi
    for index in "${!SOURCE_PATHS[@]}"; do
        source=${SOURCE_PATHS[index]} target=${TARGET_PATHS[index]} kind=${SOURCE_TYPES[index]}
        if [[ $DIRECTION == pull ]]; then
            log INFO "Rsync $mode: $SOURCE_CONNECTION:$source/ -> local staging -> $target/ (delete=$(jq -r '.sync.delete' <<< "$JOB"))"
            [[ $mode == apply ]] || continue
            receive_source "$index" "$source" "$target" || return 1
        else
            sync_local_source "$mode" "$index" "$source" "$target" "$kind" || return 1
        fi
        if [[ $mode == apply ]]; then
            if totals=$(rsync_totals) && [[ $totals =~ ^[0-9]+\ [0-9]+$ ]]; then
                read -r files bytes <<< "$totals"
                file_sum=$((file_sum + 10#$files))
                byte_sum=$((byte_sum + 10#$bytes))
            else
                measured=false
            fi
        fi
    done
    if [[ $mode == apply && $measured == true ]]; then
        TRANSFER_FILES=$file_sum TRANSFER_BYTES=$byte_sum
    fi
    if [[ $mode == apply && $DIRECTION == pull ]]; then publish_pull || return 1; fi
}

reserve_partial() {
    local path=$1
    (set -o noclobber; : > "$path") || return 1
    TEMP_FILE=$path
}

commit_partial() {
    local final=$1
    mv -nT -- "$TEMP_FILE" "$final" && [[ ! -e $TEMP_FILE && -f $final && ! -L $final ]] || return 1
    TEMP_FILE=
}

check_temp_storage() {
    local root path identity
    if [[ $TEMP_ROOT != /* || ! -d $TEMP_ROOT || ! -w $TEMP_ROOT || ! -x $TEMP_ROOT ]] ||
        ! path_without_links "$TEMP_ROOT" || ! TEMP_ROOT=$(realpath -e -- "$TEMP_ROOT") ||
        ! root=$(HOST_ROOT='' mount_identity "$TEMP_ROOT"); then
        fs_error DESTINATION_NOT_WRITABLE "cannot stage a temporary archive in $TEMP_ROOT"
        return 1
    fi
    # Native TMPDIR and custom binds must not put staging inside a backup tree.
    while IFS= read -r path; do
        identity=$(mount_identity "$(host_path "$path")") || continue
        if [[ ${identity%%$'\t'*} == "${root%%$'\t'*}" ]] &&
            path_contains "${root#*$'\t'}" "${identity#*$'\t'}"; then
            fs_error DESTINATION_NOT_WRITABLE "temporary storage $TEMP_ROOT is inside $path"
            return 1
        fi
    done < <(jq -r '.paths[].path | select(startswith("/"))' <<< "$CONFIG")
    check_space "$TEMP_ROOT" "$(jq -r '.sync.min_free_space_mb' <<< "$JOB")"
}

create_archive() {
    local target index start=$SECONDS options reserve directory=$ARCHIVE_DIR
    local -a members=() flags=(--format=pax --numeric-owner)
    if [[ -z $directory ]]; then
        check_temp_storage || { record_fs_error archive; return 1; }
        TEMP_ARCHIVE_DIR=$(mktemp -d -- "$TEMP_ROOT/backupeverything.XXXXXXXXXX") ||
            { record_error ARCHIVE_FAILED archive 'cannot create private staging directory'; return 1; }
        directory=$TEMP_ARCHIVE_DIR
    else
        options=$(jq -c '.archive' <<< "$JOB")
        reserve=$(jq -r '.min_free_space_mb' <<< "$options")
        if ! { check_destination "$directory" "$options" "$reserve" && prepare_destination "$directory" "$options"; }; then
            record_fs_error archive
            return 1
        fi
    fi
    for index in "${!TARGET_PATHS[@]}"; do
        target=${TARGET_PATHS[index]}
        if ! { check_sync_target "$target" "${SOURCE_TYPES[index]}" && [[ -e $target ]]; }; then
            record_error ARCHIVE_FAILED archive "missing or unsafe mirror member: $target"
            return 1
        fi
        members+=("${target#"$MIRROR/"}")
    done
    [[ $(jq -r '.sync.acls' <<< "$JOB") == true ]] && flags+=(--acls)
    [[ $(jq -r '.sync.xattrs' <<< "$JOB") == true ]] && flags+=(--xattrs)
    ARCHIVE_FILE=$directory/$ARCHIVE_NAME
    if ! reserve_partial "$ARCHIVE_FILE.partial" ||
        ! run_logged tar "${flags[@]}" -czf "$TEMP_FILE" -C "$MIRROR" -- "${members[@]}"; then
        record_error ARCHIVE_FAILED archive 'tar could not create the compressed archive'
        return 1
    fi
    # shellcheck disable=SC2016
    if ! run_logged gzip -t -- "$TEMP_FILE" ||
        ! run_logged bash -c 'tar -tzf "$1" >/dev/null' _ "$TEMP_FILE"; then
        record_error ARCHIVE_VERIFICATION_FAILED archive 'gzip or tar integrity check failed'
        return 1
    fi
    if ! ARCHIVE_BYTES=$(stat -c %s -- "$TEMP_FILE") || ! commit_partial "$ARCHIVE_FILE"; then
        ARCHIVE_BYTES=null
        record_error ARCHIVE_FAILED archive 'could not finalize archive'
        return 1
    fi
    ARCHIVE_SECONDS=$((SECONDS-start))
    log INFO "Archive verified and finalized: $ARCHIVE_FILE ($ARCHIVE_BYTES bytes, ${ARCHIVE_SECONDS}s)"
}

copy_local() {
    local directory=$1 options=$2 reserve=$3 final
    final=$directory/$ARCHIVE_NAME
    if ! { check_destination "$directory" "$options" "$reserve" "$ARCHIVE_BYTES" &&
        prepare_destination "$directory" "$options"; }; then
        record_fs_error "$COPY_STAGE"
        return 1
    fi
    if ! reserve_partial "$final.partial" ||
        ! run_logged cp --preserve=timestamps -- "$ARCHIVE_FILE" "$TEMP_FILE" ||
        ! run_logged cmp -s -- "$ARCHIVE_FILE" "$TEMP_FILE" ||
        ! commit_partial "$final"; then
        record_error COPY_FAILED "$COPY_STAGE" "local copy could not be verified and finalized: $directory"
        discard_partial
        return 1
    fi
}

remote_command() {
    local operation=$1
    shift
    run_logged timeout --kill-after=5s "${TRANSFER_LIMIT}s" ssh "${SSH_FLAGS[@]}" -- "$SSH_HOST" \
        bash -s -- "$operation" "$SSH_DIRECTORY" "$ARCHIVE_NAME" "$JOB_NAME" "$@" \
        < <(cat -- "$LIB/retention.sh" "$LIB/remote.sh")
}

prepare_ssh() {
    local copy=$1 destination=${2:-} connect server arg
    SSH_DIRECTORY=${destination#*:/}
    SSH_DIRECTORY=/$SSH_DIRECTORY
    TRANSFER_LIMIT=$(jq -r '.transfer_timeout_seconds' <<< "$copy")
    connect=$(jq -r '.connect_timeout_seconds' <<< "$copy")
    SSH_CONNECTION=$(jq -r '.connection // .source_connection // empty' <<< "$copy") || return 1
    if [[ -n $SSH_CONNECTION ]]; then
        server=$(jq -c --arg n "$SSH_CONNECTION" '.ssh_connections[$n]' <<< "$CONFIG") || return 1
        managed_ssh "$SSH_CONNECTION" "$server" "$connect" || return 1
        # rsync parses -e itself. Keep spaces in native paths inside each argument.
        SSH_RSH=ssh
        for arg in "${SSH_FLAGS[@]}"; do SSH_RSH+=" '$arg'"; done
    else
        SSH_HOST=${destination%%:*}
        SSH_FLAGS=(-oBatchMode=yes -oStrictHostKeyChecking=yes -oUpdateHostKeys=no -oClearAllForwardings=yes
                   "-oConnectTimeout=$connect" -oServerAliveInterval=10 -oServerAliveCountMax=2)
        SSH_RSH="ssh ${SSH_FLAGS[*]}"
    fi
}

prepare_copy_ssh() {
    prepare_ssh "$@" || { record_error COPY_FAILED "$COPY_STAGE" "$SSH_ERROR"; return 1; }
}

ssh_preflight() {
    local rc code message='' diagnostic=''
    if [[ -n $SSH_CONNECTION ]]; then
        # Keep the normal child supervisor. Only report a bounded, classified failure.
        TEMP_FILE=$(mktemp -- "$STATE_DIR/.ssh-check.XXXXXXXX") ||
            { record_error COPY_FAILED "$COPY_STAGE" 'Cannot stage SSH diagnostics'; return 1; }
        BACKUP_LOG_FILE='' remote_command "$@" > "$TEMP_FILE" 2>&1
        rc=$?
        if (( rc != 0 )); then diagnostic=$(tail -c 8192 -- "$TEMP_FILE"); fi
        discard_partial
    else
        remote_command "$@"
        rc=$?
    fi
    if (( rc != 0 )); then
        message="SSH destination preflight failed (exit $rc)"
        if (( rc == 42 )); then
            code=INSUFFICIENT_SPACE
        elif [[ -n $SSH_CONNECTION ]]; then
            ssh_failure "$SSH_CONNECTION" "$rc" "$diagnostic"
            code=$SSH_FAILURE_CODE message=$SSH_ERROR
        else
            case $rc in
                43) code=DESTINATION_NOT_WRITABLE ;;
                124) code=REMOTE_UNREACHABLE ;;
                255) code=REMOTE_UNREACHABLE; message+=". Check host key trust, authentication and connectivity." ;;
                *) code=COPY_FAILED ;;
            esac
        fi
        record_error "$code" "$COPY_STAGE" "$message"
        return 1
    fi
}

copy_remote_files() {
    local copy=$1 destination=$2 reserve=$3 index source relative encoded target kind
    local -a scoped=()
    prepare_copy_ssh "$copy" "$destination" || return 1
    for index in "${!TARGET_PATHS[@]}"; do
        source=${TARGET_PATHS[index]} kind=${SOURCE_TYPES[index]}
        if ! { check_sync_target "$source" "$kind" && [[ -e $source ]]; }; then
            record_error COPY_FAILED "$COPY_STAGE" "missing or unsafe mirror member: $source"
            return 1
        fi
        relative=${source#"$MIRROR/"}
        # SSH joins command arguments into shell text. Encode arbitrary source names.
        encoded=$(printf '%s' "$relative" | base64 -w0) ||
            { record_error COPY_FAILED "$COPY_STAGE" 'cannot encode mirror path'; return 1; }
        ssh_preflight files "$((reserve * 1024 * 1024))" "$kind" "$encoded" || return 1
        target=$destination/$relative
        scoped=()
        if [[ $kind == dir ]]; then
            source+=/ target+=/
            scoped=("${DIRECTORY_FLAGS[@]}")
        fi
        log INFO "Rsync SSH: $source -> $target"
        if ! run_logged timeout --kill-after=5s "${TRANSFER_LIMIT}s" \
            rsync "${RSYNC_FLAGS[@]}" "${scoped[@]}" --protect-args --one-file-system \
            -e "$SSH_RSH" -- "$source" "$target"; then
            record_error COPY_FAILED "$COPY_STAGE" "remote rsync failed at $target"
            return 1
        fi
    done
}

copy_remote() {
    local copy=$1 destination=$2 reserve=$3 digest
    prepare_copy_ssh "$copy" "$destination" || return 1
    ssh_preflight preflight "$((reserve * 1024 * 1024 + ARCHIVE_BYTES))" || return 1
    if ! digest=$(sha256sum < "$ARCHIVE_FILE"); then
        record_error COPY_FAILED "$COPY_STAGE" "could not hash archive for remote verification"
        return 1
    fi
    if run_logged timeout --kill-after=5s "${TRANSFER_LIMIT}s" \
        rsync -t --protect-args -e "$SSH_RSH" -- "$ARCHIVE_FILE" "$destination/.$ARCHIVE_NAME.partial" &&
        remote_command finalize "${digest%% *}"; then
        return 0
    fi
    record_error COPY_FAILED "$COPY_STAGE" "remote transfer or verification failed at $destination"
    TRANSFER_LIMIT=5 remote_command cleanup || log WARN 'Remote temporary-file cleanup failed'
    return 1
}
