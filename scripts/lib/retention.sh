#!/usr/bin/env bash

# These functions also run on SSH destinations. Keep them independent of local state and logging.
run_id_pattern='[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}_([0-9]{19})_[0-9a-f]{12}'

prune_archives() (
    local directory=$1 job=$2 keep=$3 mode=${4:-apply} item name records record index=0
    local pattern="^${job}_${run_id_pattern}\.tar\.gz$"
    local -a completed=()
    [[ $keep =~ ^[0-9]+$ && $job =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$ && -d $directory &&
        ! -L $directory ]] || return 1
    (( keep > 0 )) || return 0
    shopt -s nullglob
    for item in "$directory/$job"_*.tar.gz; do
        name=${item##*/}
        if [[ -f $item && ! -L $item && $name =~ $pattern ]]; then
            completed+=("${BASH_REMATCH[1]} $name")
        fi
    done
    # Preview assumes one new archive that ranks first. Never remove anything in preview mode.
    [[ $mode == preview ]] && index=1
    (( ${#completed[@]} + index > keep )) || return 0
    records=$(printf '%s\n' "${completed[@]}" | LC_ALL=C sort -r) || return 1
    while IFS= read -r record; do
        if (( index >= keep )); then
            item=$directory/${record#* }
            if [[ $mode == preview ]]; then
                printf 'Would expire after a successful new archive: %s\n' "$item"
            else
                [[ -f $item && ! -L $item ]] && rm -- "$item" || return 1
                printf 'Expired archive: %s\n' "$item"
            fi
        fi
        index=$((index + 1))
    done <<< "$records"
)
