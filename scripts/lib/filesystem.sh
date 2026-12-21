#!/usr/bin/env bash

host_path() {
    if [[ $1 == / && -n $HOST_ROOT ]]; then
        printf '%s' "$HOST_ROOT"
    else
        printf '%s%s' "$HOST_ROOT" "$1"
    fi
}
timestamp() { date --iso-8601=seconds; }
path_contains() { [[ $1 == "$2" || $2 == / || $1 == "$2/"* ]]; }
path_overlap() { path_contains "$1" "$2" || path_contains "$2" "$1"; }

fs_error() { FS_CODE=$1; FS_MESSAGE=$2; return 1; }

path_without_links() {
    local current=$1
    # Checking each component also rejects a link that happens to resolve to the same spelling.
    while [[ $current != / && -n $current ]]; do
        [[ ! -L $current ]] || return 1
        current=${current%/*}
    done
}

lookup_mount() {
    local existing=$1 entry parts
    entry=$(findmnt --json --first-only --target "$existing" --output TARGET,MAJ:MIN,FSROOT,VFS-OPTIONS,FS-OPTIONS) ||
        return 1
    parts=$(jq -er '.filesystems[0] | .target, ."maj:min", .fsroot, (."vfs-options" + "," + ."fs-options")' <<< "$entry") ||
        return 1
    mapfile -t MOUNT_FIELDS <<< "$parts"
    [[ ${#MOUNT_FIELDS[@]} == 4 ]] && path_contains "$existing" "${MOUNT_FIELDS[0]}" || return 1
    [[ -z $HOST_ROOT ]] || path_contains "${MOUNT_FIELDS[0]}" "$HOST_ROOT"
}

inspect_path() {
    local path=$1 mode=$2 ancestor=$1 kind=DESTINATION
    [[ $mode == source ]] && kind=SOURCE
    path_without_links "$path" ||
        { fs_error "${kind}_NOT_MOUNTED" "symbolic link in configured path: $path"; return 1; }
    while [[ ! -e $ancestor && $ancestor != / ]]; do
        ancestor=${ancestor%/*}
        ancestor=${ancestor:-/}
    done
    if ! lookup_mount "$ancestor"; then
        fs_error "${kind}_NOT_MOUNTED" "no host mount covers $path"
        return 1
    fi
    case $mode in
        source)
            if [[ ! -e $path ]]; then
                fs_error SOURCE_NOT_FOUND "source does not exist: $path"
                return 1
            fi
            if [[ ! -r $path ]] || { [[ -d $path ]] && [[ ! -x $path ]]; } ||
                [[ ! -d $path && ! -f $path ]]; then
                fs_error SOURCE_NOT_FOUND "source must be a readable regular file or searchable directory: $path"
                return 1
            fi ;;
        write)
            if [[ ! -d $ancestor || ! -w $ancestor || ! -x $ancestor ||
                ,${MOUNT_FIELDS[3]}, == *,ro,* ]]; then
                fs_error DESTINATION_NOT_WRITABLE "expected a writable directory on a writable mount: $path"
                return 1
            fi ;;
    esac
}

read_mount_table() {
    local mount_json
    mount_json=$(findmnt --json --list --output TARGET) &&
        MOUNT_TARGETS=$(jq -r '.filesystems[].target' <<< "$mount_json")
}

reject_nested_mounts() {
    local path=$1 mount
    while IFS= read -r mount; do
        if [[ $mount == "$path/"* ]]; then
            fs_error MOUNT_NOT_AVAILABLE "nested mount $mount inside $path; configure narrower roots"
            return 1
        fi
    done <<< "$MOUNT_TARGETS"
}

mount_guard() {
    local options=$1 covered=${MOUNT_FIELDS[0]} required expected marker
    required=$(jq -r '.required_mount // empty' <<< "$options") || return 1
    marker=$(jq -r '.sentinel.path // empty' <<< "$options") || return 1
    if [[ -n $required ]]; then
        required=$(host_path "$required")
        if ! path_without_links "$required" || [[ ! -d $required ]] ||
            ! lookup_mount "$required" || [[ ${MOUNT_FIELDS[0]} != "$required" || $covered != "$required" ]]; then
            fs_error MOUNT_NOT_AVAILABLE "required mount is unavailable: $required"
            return 1
        fi
        if [[ -n $HOST_ROOT && -z $marker ]]; then
            fs_error MOUNT_NOT_AVAILABLE "a sentinel is required to verify external mount identity under HOST_ROOT: $required"
            return 1
        fi
    fi
    if [[ -n $marker ]]; then
        marker=$(host_path "$marker")
        expected=$(jq -r '.sentinel.value' <<< "$options") || return 1
        if ! path_without_links "$marker" || [[ ! -f $marker || ! -r $marker ]] ||
            ! lookup_mount "$marker" ||
            [[ ${MOUNT_FIELDS[0]} != "$covered" ]] ||
            { ! cmp -s -- "$marker" <(printf '%s\n' "$expected") &&
              ! cmp -s -- "$marker" <(printf '%s' "$expected"); }; then
            fs_error MOUNT_NOT_AVAILABLE "external filesystem sentinel is missing or does not match: $marker"
            return 1
        fi
    fi
}

mount_identity() {
    local path=$1 ancestor=$1 suffix
    path_without_links "$path" || return 1
    while [[ ! -e $ancestor && $ancestor != / ]]; do
        ancestor=${ancestor%/*}
        ancestor=${ancestor:-/}
    done
    lookup_mount "$ancestor" || return 1
    suffix=${path#"${MOUNT_FIELDS[0]}"}
    printf '%s\t%s' "${MOUNT_FIELDS[1]}" "${MOUNT_FIELDS[2]%/}/${suffix#/}"
}

check_mount_aliases() {
    local rows path write owner identity device root i j job=${JOB_NAME:-}
    local -a paths=() devices=() roots=() writes=() owners=()
    rows=$(jq -r '.paths[] | select(.path | startswith("/")) | [.path,.write,(.job // "")] | join("\t")' <<< "$CONFIG") ||
        return 1
    while IFS=$'\t' read -r path write owner; do
        identity=$(mount_identity "$(host_path "$path")") || continue
        IFS=$'\t' read -r device root <<< "$identity"
        paths+=("$path") devices+=("$device") roots+=("${root%/}") writes+=("$write") owners+=("$owner")
    done <<< "$rows"
    # The config file, runtime and state must never be covered by a backup path, including a bind alias.
    for path in "$CONFIG_INPUT" "$RUN_DIR" "$STATE_DIR" ${DATA_DIR:+"$DATA_DIR/ssh"}; do
        identity=$(HOST_ROOT='' mount_identity "$path") || continue
        IFS=$'\t' read -r device root <<< "$identity"
        paths+=("$path") devices+=("$device") roots+=("${root%/}") writes+=(protected) owners+=('')
    done
    for i in "${!paths[@]}"; do
        for (( j=i+1; j<${#paths[@]}; j++ )); do
            [[ ${devices[i]} == "${devices[j]}" ]] || continue
            [[ ${owners[i]} == "$job" || ${owners[j]} == "$job" ||
                -z ${owners[i]} || -z ${owners[j]} ]] || continue
            [[ ${writes[i]} != false || ${writes[j]} != false ]] || continue
            [[ ${writes[i]} != protected || ${writes[j]} != protected ]] || continue
            if path_overlap "${roots[i]:-/}" "${roots[j]:-/}"; then
                fs_error DESTINATION_NOT_MOUNTED "mapped paths overlap on the same filesystem: ${paths[i]} and ${paths[j]}"
                return 1
            fi
        done
    done
}

check_space() {
    local path=$1 reserve_mb=$2 extra=${3:-0} output bytes inodes
    while [[ ! -e $path && $path != / ]]; do
        path=${path%/*}
        path=${path:-/}
    done
    output=$(timeout 30s df -B1 --output=avail,iavail -- "$path") ||
        { fs_error INTERNAL_ERROR "cannot measure free space at $path"; return 1; }
    read -r bytes inodes <<< "${output##*$'\n'}"
    [[ $bytes =~ ^[0-9]+$ && ( $inodes == - || $inodes =~ ^[0-9]+$ ) ]] ||
        { fs_error INTERNAL_ERROR "invalid disk space measurement at $path"; return 1; }
    FREE_MEASURED=$bytes
    log INFO "Available space at $path: $bytes bytes, $inodes free inodes"
    if (( bytes < reserve_mb * 1024 * 1024 + extra )) || [[ $inodes == 0 ]]; then
        fs_error INSUFFICIENT_SPACE "insufficient space or free inodes at $path (reserve ${reserve_mb} MiB, new data $extra bytes)"
        return 1
    fi
}

check_destination() {
    local path=$1 options=$2 reserve=$3 extra=${4:-0}
    inspect_path "$path" write && mount_guard "$options" && reject_nested_mounts "$path" &&
        allow_destination "$path" "$options" && check_space "$path" "$reserve" "$extra"
}

allow_destination() {
    local path=$1 options=$2
    [[ -d $path ]] || jq -e '.force == true' <<< "$options" >/dev/null ||
        fs_error DESTINATION_NOT_FOUND "destination does not exist: $path (create it or set force: true on this destination)"
}

prepare_destination() {
    local path=$1 options=$2
    inspect_path "$path" write && mount_guard "$options" && reject_nested_mounts "$path" &&
        allow_destination "$path" "$options" || return 1
    if [[ ! -d $path ]]; then
        mkdir -p -- "$path" ||
            { fs_error DESTINATION_NOT_WRITABLE "cannot create destination directory: $path"; return 1; }
    fi
}

make_mirror_directory() {
    local path=$1
    inspect_path "$path" write || return 1
    # Anchor subdirectory creation in the existing mirror so mkdir cannot recreate its root.
    if ! (cd -- "$MIRROR" && { [[ $path == "$MIRROR" ]] || mkdir -p -- "${path#"$MIRROR/"}"; }); then
        fs_error DESTINATION_NOT_WRITABLE "cannot create mirror subdirectory: $path"
        return 1
    fi
}
