#!/usr/bin/env bash
# Called under timeout. Only inspect local destinations, never contact SSH.
set -uo pipefail
LIB=${BASH_SOURCE[0]%/*}
# shellcheck source=filesystem.sh
source "$LIB/filesystem.sh"
# shellcheck source=retention.sh
source "$LIB/retention.sh"
declare -A usage

measure() {
    local options=$1 path=$2 reserve=$3 owner=$4 device output size used free percent inodes inventory
    local low=false count=null bytes=null
    inspect_path "$path" write && mount_guard "$options" && reject_nested_mounts "$path" &&
        allow_destination "$path" "$options" || return 1
    device=${MOUNT_FIELDS[1]}
    if [[ -d $path && -n $owner ]]; then
        # Only finalized, direct children, matching the retention grammar.
        if inventory=$(find "$path" -maxdepth 1 -type f -regextype posix-extended \
            -regex ".*/${owner}_${run_id_pattern}[.]tar[.]gz" -printf '%s %n\n' |
            LC_ALL=C awk '
              {n++; sum+=$1; if ($2!=1) linked=1}
              END {printf "%d %s\n",n,linked?"null":sprintf("%.0f",sum)}'); then
            read -r count bytes <<< "$inventory"
        fi
    fi
    while [[ ! -d $path && $path != / ]]; do path=${path%/*}; path=${path:-/}; done
    if [[ -z ${usage[$device]:-} ]]; then
        output=$(df -B1 --output=size,used,avail,pcent,iavail -- "$path") || return 1
        usage[$device]=${output##*$'\n'}
    fi
    read -r size used free percent inodes <<< "${usage[$device]}"
    percent=${percent%%%}
    [[ $size =~ ^[0-9]+$ && $used =~ ^[0-9]+$ && $free =~ ^[0-9]+$ &&
       $percent =~ ^[0-9]+$ ]] || return 1
    if (( free < reserve*1024*1024 )) || [[ $inodes == 0 ]]; then low=true; fi
    printf '{"available":true,"capacity_bytes":%s,"free_bytes":%s,"used_bytes":%s,"usage_percent":%s,"low_space":%s,"count":%s,"backup_size_bytes":%s}' \
        "$size" "$free" "$used" "$percent" "$low" "$count" "$bytes"
}

read_mount_table || exit 1
while IFS= read -r options; do
    # Keep the cache in this shell across measurements.
    mapfile -t fields < <(jq -r '.id,.path,.reserve,(.owner // "")' <<< "$options")
    printf '{"key":"%s","value":' "${fields[0]}"
    measure "$options" "$(host_path "${fields[1]}")" "${fields[2]}" "${fields[3]}" || printf '{"available":false}'
    printf '}\n'
done | jq -sc 'from_entries'
