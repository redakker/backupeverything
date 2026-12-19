#!/usr/bin/env bash

# The only persistent scheduler information is the oldest outstanding deadline.
# Ask the installed scheduler itself to evaluate the five fields. This disposable
# crontab contains only no-ops, even if a minute boundary passes during probing.
forecast_jobs() {
    local rows output name instant utc
    rows=$(jq -r '.jobs[]|select(.enabled)|.schedule+" : "+.name' <<< "$CONFIG") || return 1
    if [[ -z $rows ]]; then printf '{}'; return; fi
    output=$(timeout -k 1 0.4 supercronic -no-reap -debug -json /dev/stdin <<< "$rows" 2>&1) || :
    jq -r 'select(.msg|startswith("job will run next at ")) |
        [."job.command"[2:],.msg[21:46]] | @tsv' <<< "$output" |
    while IFS=$'\t' read -r name instant; do
        [[ $instant =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}\ [+-][0-9]{4}$ ]] || continue
        utc=$(date -u -d "$instant" +%FT%TZ) || continue
        printf '%s\t%s\n' "$name" "$utc"
    done | jq -Rsc 'split("\n")|map(select(length>0)|split("\t")|{key:.[0],value:.[1]})|from_entries'
}

runtime_reports() {
    local name report state
    while IFS= read -r name; do
        report=$(read_report "$name") || continue
        state=$(jq -r '.status' <<< "$report")
        case $state in
            running) if flock -n "$STATE_DIR/locks/job-$name.lock" true; then state=interrupted; fi ;;
            failed|partial|success) ;;
            *) continue ;;
        esac
        printf '{"key":"%s","value":"%s"}\n' "$name" "$state"
    done <<< "$job_names" | jq -sc 'from_entries'
}

# Only this scheduler's worker writes its registry and deadline files.
metadata_write() (
    local path=$1 input=$2 tmp
    [[ -n $DATA_DIR && -d $DATA_DIR && ! -L $DATA_DIR && ! -L $path ]] || return 1
    if [[ -f $path ]] && cmp -s -- "$path" - <<< "$input"; then return 0; fi
    tmp=$(mktemp "$DATA_DIR/.metadata.XXXXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    printf '%s\n' "$input" > "$tmp" && jq -e . "$tmp" >/dev/null && mv -fT -- "$tmp" "$path"
)

monitor_snapshot() {
    local now stats reports data
    now=$(date -u +%FT%TZ)
    if ! jq -e --arg at "$now" --argjson n "$enabled_count" \
        'length==$n and all(.[];.>$at)' <<< "$forecast" >/dev/null; then
        forecast=$(forecast_jobs) || forecast='{}'
    fi
    stats=null
    if [[ -n $DATA_DIR && ! -L $DATA_DIR && ! -e $STATE_DIR/statistics.failed ]]; then
        stats=$(read_statistics) || stats=null
    fi
    reports=$(runtime_reports) || reports='{}'
    if (( SECONDS >= measure_at )) || [[ $reports != "$last_reports" && $last_reports != '{}' ]]; then
        if ! storage=$(HOST_ROOT=$HOST_ROOT timeout -k 1 5 bash "$LIB/storage.sh" <<< "$destinations"); then
            storage=$(jq -sc 'map({key:.id,value:{available:null}})|from_entries' <<< "$destinations")
        fi
        measure_at=$((SECONDS+60))
    fi
    last_reports=$reports
    data=$(printf '%s\n' "$CONFIG" "$stats" "$reports" "$forecast" "$deadlines" "$storage" |
        TZ=UTC jq -cse -L "$LIB" --arg at "$now" --arg version "$version" --argjson uptime "$SECONDS" \
        'include "monitor"; snapshot($at;$uptime;$version)') || return 1
    deadlines=$(jq -c .deadlines <<< "$data") || return 1
    metadata_write "$DATA_DIR/deadlines.json" "$deadlines" || log WARN 'Monitoring deadlines could not be saved'
    snapshot=$data
}

# One connection per topic, private client settings shared only within a batch.
monitor_send() {
    local topic=$1 payload=$2 mode=${3:-retain}
    [[ ! -e $RUN_DIR/monitor.stop || $mode == live ]] || return 1
    local -a flags=(-q 1 -t "$topic")
    if [[ $mode == retain ]]; then flags+=(-r); fi
    if [[ -z $payload ]]; then flags+=(-n); else flags+=(-s); fi
    timeout -k 1 "$seconds" mosquitto_pub "${args[@]}" "${flags[@]}" <<< "$payload" >/dev/null 2>&1
}

send_rows() {
    local topic payload
    [[ -n $1 ]] || return 0
    while IFS=$'\t' read -r topic payload; do
        monitor_send "$topic" "$payload" || return 1
    done <<< "$1"
}

# A damaged registry must never authorize deletion outside our own namespaces.
reconcile_topics() {
    local states=$1 configs=$2 previous='[]' wanted pending obsolete topic
    if [[ -n $DATA_DIR && ! -L $DATA_DIR && -f $registry && ! -L $registry ]]; then
        previous=$(jq -ce --arg id "$instance" '
          select(type=="array") | map(select(type=="string" and
            (test("^backupeverything/v1/"+$id+"/(status|(storage|jobs)/[A-Za-z0-9_-]+/state)\\z") or
             test("^[A-Za-z0-9_-]+/(binary_sensor|sensor)/be_"+$id+"/[A-Za-z0-9_-]+/config\\z"))))' \
          "$registry") || previous='[]'
    fi
    wanted=$(printf '%s\n' "$states" "$configs" | jq -Rsc 'split("\n")|map(select(length>0)|split("\t")[0])|unique') || return 1
    pending=$(printf '%s\n' "$previous" "$wanted" | jq -sc 'add|unique') || return 1
    metadata_write "$registry" "$pending" || log WARN 'Monitoring topic registry unavailable'
    send_rows "$states" || return 1
    obsolete=$(printf '%s\n' "$previous" "$wanted" | jq -sr '.[0]-.[1]|.[]') || return 1
    if [[ -n $obsolete ]]; then
        while IFS= read -r topic; do monitor_send "$topic" '' || return 1; done <<< "$obsolete"
    fi
    send_rows "$configs" || return 1
    metadata_write "$registry" "$wanted" || log WARN 'Monitoring topic registry unavailable'
}

monitor_publish() (
    local mode=$1 options seconds conf states='' configs='' pulse
    local -a args
    mqtt_prepare || return 1
    (( seconds<=3 )) || seconds=3
    if [[ $mode == offline ]]; then
        monitor_send "$root/heartbeat" "$(jq -cn '{online:false,updated_at:(now|todateiso8601)}')" live
        return
    fi
    if [[ $monitoring == true ]]; then
        states=$(jq -r -L "$LIB" --arg root "$root" 'include "monitor";
            states($root)|.topic+"\t"+(.value|tojson)' <<< "$snapshot") || return 1
    fi
    local result=0
    if [[ $mode == reconcile ]]; then
        if [[ $discovery == true ]]; then
            configs=$(jq -r -L "$LIB" --arg root "$root" --argjson mqtt "$options" 'include "discovery";
                discovery($root;$mqtt)|.topic+"\t"+(.value|tojson)' <<< "$snapshot") || result=1
        fi
        if (( result==0 )); then
            reconcile_topics "$states" "$configs" || result=1
        else
            send_rows "$states" || return 1
        fi
    else
        send_rows "$states" || return 1
    fi
    if [[ $monitoring == true ]]; then
        pulse=$(jq -cn '{online:true,updated_at:(now|todateiso8601)}')
        monitor_send "$root/heartbeat" "$pulse" live || return 1
    fi
    return "$result"
)

monitor_loop() {
    local instance=$1 monitoring=$2 root=backupeverything/v1/$1 registry=$DATA_DIR/topics-$1.json
    local interval discovery job_names enabled_count version destinations snapshot storage measure_at=0 last_reports='{}'
    local forecast='{}' deadlines='{}' next=0 reconcile=0 mode stopping=false retry=0
    trap 'stopping=true' TERM INT
    exec 6>>"$RUN_DIR/monitor.lock" && flock -n 6 || return 1
    interval=$(jq -r '.mqtt.monitoring.heartbeat_interval' <<< "$CONFIG")
    discovery=$(jq -r '.mqtt.homeassistant.enabled' <<< "$CONFIG")
    job_names=$(jq -r '.jobs[].name' <<< "$CONFIG")
    enabled_count=$(jq '[.jobs[]|select(.enabled)]|length' <<< "$CONFIG")
    version=$(bash "$SCRIPT_DIR/backup.sh" --version)
    version=${version##* }
    destinations=$(jq -c -L "$LIB" 'include "monitor"; destinations' <<< "$CONFIG") || return 1
    if [[ -n $DATA_DIR && ! -L $DATA_DIR && -f $DATA_DIR/deadlines.json && ! -L $DATA_DIR/deadlines.json ]]; then
        deadlines=$(TZ=UTC jq -ce -L "$LIB" 'include "statistics"; select(type=="object" and
            all(.[]; .==null or (.due|utc)))' "$DATA_DIR/deadlines.json") || deadlines='{}'
    fi
    # A private, unlinked FIFO provides a fractional Bash timer without a
    # polling subprocess or any blocking writer in the backup engine.
    local timer=$RUN_DIR/monitor.timer.$BASHPID
    mkfifo "$timer" && exec 5<>"$timer" && unlink "$timer" || return 1
    while [[ $stopping == false ]]; do
        if (( SECONDS>=next )) || [[ -e $RUN_DIR/monitor.changed && $SECONDS -ge $retry ]]; then
            rm -f -- "$RUN_DIR/monitor.changed"
            mode=refresh
            if (( SECONDS>=reconcile )); then mode=reconcile; fi
            if { [[ $monitoring == false ]] || monitor_snapshot; } && monitor_publish "$mode"; then
                if [[ $monitoring == false ]]; then return 0; fi
                if [[ $mode == reconcile ]]; then reconcile=$((SECONDS+3600)); fi
                next=$((SECONDS+interval))
            else
                log WARN 'Monitoring refresh failed, will retry the latest state'
                reconcile=0 retry=$((SECONDS+interval)) next=$retry
            fi
        fi
        read -r -t 0.25 -u 5 _ || :
    done
    if [[ $monitoring == true ]]; then monitor_publish offline || :; fi
}
