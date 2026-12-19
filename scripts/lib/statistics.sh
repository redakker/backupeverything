#!/usr/bin/env bash

# -R -s keeps parse/schema errors distinct from I/O or jq failures.
read_statistics() {
    [[ -f $DATA_DIR/statistics.json && ! -L $DATA_DIR/statistics.json ]] || return 1
    TZ=UTC jq -Rsc -L "$LIB" 'include "statistics"; checked' "$DATA_DIR/statistics.json"
}

statistics_transaction() (
    local file=$DATA_DIR/statistics.json archive index=0 temp current=null names report=${1:-null}
    [[ -n $DATA_DIR && ! -L $DATA_DIR ]] && mkdir -p -- "$DATA_DIR" || return 1
    # Prepare immutable inputs before competing for the lock on slower hosts.
    names=$(jq -c '[.jobs[].name]|sort' <<< "$CONFIG") || return 1
    if [[ $report != null ]]; then
        report=$(jq -c --argjson bytes "${TRANSFER_BYTES:-null}" --argjson files "${TRANSFER_FILES:-null}" \
            --argjson signal "${INTERRUPT_CODE:-null}" '. + {bytes:$bytes,files:$files,signal:$signal}' <<< "$report") || return 1
    fi
    [[ ! -L $DATA_DIR/statistics.lock && ( ! -e $DATA_DIR/statistics.lock || -f $DATA_DIR/statistics.lock ) ]] || return 1
    exec 3>>"$DATA_DIR/statistics.lock" && flock -w 5 3 || return 1
    [[ ! -L $file ]] || return 1
    if [[ -e $file ]]; then
        current=$(read_statistics) || return 1
        if [[ $current == null ]]; then
            archive=$file.old
            while [[ -e $archive || -L $archive ]]; do
                index=$((index+1))
                archive=$file.$index.old
            done
            printf '[WARN] Invalid JSON or incompatible statistics schema in %s\n' "$file" >&2
            mv -nT -- "$file" "$archive" && [[ ! -e $file ]] || return 1
            printf '[WARN] Previous statistics saved as %s\n' "$archive" >&2
        elif [[ $report == null && $(jq -c '.jobs|keys' <<< "$current") == "$names" ]]; then
            return 0
        fi
    fi
    temp=$(mktemp -- "$DATA_DIR/.statistics.XXXXXXXX") || return 1
    trap 'rm -f -- "$temp"' EXIT
    jq -L "$LIB" --argjson names "$names" --argjson report "$report" \
        'include "statistics"; update($names;$report;now|todateiso8601)' <<< "$current" > "$temp" &&
        TZ=UTC jq -Rse -L "$LIB" 'include "statistics"; checked' "$temp" >/dev/null &&
        mv -fT -- "$temp" "$file" || return 1
    if [[ $current == null ]]; then printf '[INFO] New statistics file initialized\n' >&2; fi
)

save_statistics() {
    if statistics_transaction "$@"; then
        rm -f -- "$STATE_DIR/statistics.failed" || :
    else
        printf '[WARN] Statistics unavailable, check data permissions, space and lock\n' >&2
        touch -h -- "$STATE_DIR/statistics.failed" || :
    fi
}

# Read only the completed rsync footer. Unrecognized or missing results invalidate
# the whole transfer measurement, never the transfer itself.
rsync_totals() {
    tail -n 16 -- "$BACKUP_LOG_FILE" | LC_ALL=C awk '
        /^Number of regular files transferred: [0-9,]+$/ {files=$NF; f++}
        /^Total transferred file size: [0-9,]+ bytes$/ {bytes=$5; b++}
        END {if (f!=1 || b!=1) exit 1; gsub(/,/,"",files); gsub(/,/,"",bytes); print files,bytes}'
}
