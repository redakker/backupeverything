#!/usr/bin/env bash
# Transmitted to a trusted SSH backup endpoint after retention.sh.

set -euo pipefail
operation=$1 directory=$2 archive=$3 job=$4
shift 4
[[ $directory =~ ^/[A-Za-z0-9_./-]+$ && $archive =~ ^${job}_${run_id_pattern}\.tar\.gz$ &&
    $job =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$ ]] || exit 43
[[ $(realpath -e -- "$directory") == "$directory" && -d $directory && -w $directory ]] || exit 43
partial=$directory/.$archive.partial
final=$directory/$archive
case $operation in
    preflight)
        [[ ! -e $partial && ! -L $partial && ! -e $final && ! -L $final ]] || exit 43
        output=$(df -B1 --output=avail,iavail -- "$directory") || exit 43
        read -r free inodes <<< "${output##*$'\n'}"
        [[ $free =~ ^[0-9]+$ && ( $inodes == - || $inodes =~ ^[0-9]+$ ) ]] || exit 43
        (( free >= $1 )) && [[ $inodes != 0 ]] || exit 42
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
