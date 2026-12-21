#!/usr/bin/env bash
# Transmitted to a trusted SSH backup endpoint after retention.sh.

set -euo pipefail
operation=$1 directory=$2
[[ $directory =~ ^/[A-Za-z0-9_./-]+$ ]] || exit 43
[[ $(realpath -e -- "$directory") == "$directory" && -d $directory && -w $directory && -x $directory ]] || exit 43
if [[ $operation == check ]]; then exit 0; fi
archive=$3 job=$4
shift 4
[[ $job =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$ && $archive =~ ^${job}_${run_id_pattern}\.tar\.gz$ ]] || exit 43
partial=$directory/.$archive.partial
final=$directory/$archive
check_remote_space() {
    local output free inodes
    output=$(df -B1 --output=avail,iavail -- "$directory") || exit 43
    read -r free inodes <<< "${output##*$'\n'}"
    [[ $free =~ ^[0-9]+$ && ( $inodes == - || $inodes =~ ^[0-9]+$ ) ]] || exit 43
    (( free >= $1 )) && [[ $inodes != 0 ]] || exit 42
}

case $operation in
    preflight)
        [[ ! -e $partial && ! -L $partial && ! -e $final && ! -L $final ]] || exit 43
        check_remote_space "$1"
        ;;
    files)
        check_remote_space "$1"
        relative=$(printf '%s' "$3" | base64 -d) || exit 43
        [[ -n $relative && $relative != /* && $relative != */ ]] || exit 43
        cd -- "$directory" || exit 43
        umask 077
        # The configured root must exist. Create only the source's own parents.
        IFS=/ read -r -a parts <<< "$relative"
        target=.
        for part in "${parts[@]}"; do
            [[ -n $part && $part != . && $part != .. ]] || exit 43
            target+=/$part
            [[ ! -L $target ]] || exit 43
        done
        case $2 in
            dir) mkdir -p -- "$target" || exit 43 ;;
            file)
                [[ ! -e $target || -f $target ]] || exit 43
                mkdir -p -- "${target%/*}" || exit 43 ;;
            *) exit 43 ;;
        esac
        ;;
    finalize)
        [[ -f $partial && ! -L $partial && ! -e $final && ! -L $final ]] || exit 43
        digest=$(sha256sum < "$partial") || exit 43
        [[ ${digest%% *} == "$1" ]] || exit 43
        mv -nT -- "$partial" "$final" && [[ ! -e $partial && -f $final ]] || exit 43
        ;;
    cleanup)
        [[ ! -L $partial ]] && rm -f -- "$partial"
        ;;
    prune)
        prune_archives "$directory" "$job" "$1"
        ;;
    *) exit 43 ;;
esac
