#!/usr/bin/env bats

load '../fixtures/common.bash'

setup() {
    setup_fixture
    data=$BACKUP_STATE_DIR/data
    stats=$data/statistics.json
    service=
    broker=
    export TEST_USER=writer TEST_PASS=private
}

teardown() {
    if [[ -n $service ]]; then kill "$service" || :; wait "$service" || :; fi
    if [[ -n $broker ]]; then kill "$broker" || :; wait "$broker" || :; fi
    teardown_fixture
}

@test "statistics count real successes, transfers and failures without MQTT, ignoring previews" {
    "${BACKUP[@]}" --job documents --dry-run
    [ ! -e "$data" ]
    "${BACKUP[@]}" --job documents
    jq -e '.schema_version==1 and .instance.total_executions==1 and
        (.jobs.documents | .last_transferred_files==1 and .last_transferred_bytes==14 and
        .last_backup_size_bytes==null and .last_status=="success")' "$stats"
    ln "$stats" "$TEST_ROOT/before"
    mv "$TEST_ROOT/src" "$TEST_ROOT/moved"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    jq -e '.instance.total_executions==1' "$TEST_ROOT/before"
    jq -e '.instance.failed_executions==1 and (.jobs.documents | .last_exit_code==1 and
        .last_error=="SOURCE_NOT_FOUND" and .last_successful_execution!=null)' "$stats"
    run grep -F "$TEST_ROOT" "$stats"
    [ "$status" -eq 1 ]
    mv "$TEST_ROOT/moved" "$TEST_ROOT/src"
    yq -i '.jobs[0].name="renamed" | .jobs[0].archive.enabled=true | .jobs[0].archive.force=true' "$BACKUP_CONFIG"
    "${BACKUP[@]}" --job renamed
    jq -e '(.jobs|keys)==["renamed"] and .jobs.renamed.last_backup_size_bytes>0 and .instance.total_executions==1' "$stats"
}

@test "unsupported, damaged and incomplete statistics are preserved across upgrades and rollback" {
    "${BACKUP[@]}" --job documents
    cp "$stats" "$TEST_ROOT/good"
    local i=0 suffix filter
    for filter in '.schema_version=2' '.schema_version=0' 'del(.created_at)' '.instance.total_executions="1"' '.jobs.documents.failed_executions=-1' bad; do
        if [[ $filter == bad ]]; then echo '{' > "$stats"; else jq "$filter" "$TEST_ROOT/good" > "$stats"; fi
        cp "$stats" "$TEST_ROOT/invalid"
        "${BACKUP[@]}" --job documents
        suffix=.$i.old
        if ((i==0)); then suffix=.old; fi
        cmp "$stats$suffix" "$TEST_ROOT/invalid"
        jq -e '.schema_version==1 and .instance.total_executions==1' "$stats"
        i=$((i+1))
    done
    jq -e '.schema_version==2' "$stats.old"
    rm "$stats"
    "${BACKUP[@]}" --job documents
    jq -e '.instance.total_executions==1' "$stats"
}

@test "unwritable statistics, a busy lock and a failed archive cannot change backup results" {
    mkdir -p "$BACKUP_STATE_DIR"
    ln -s /sys "$data"
    "${BACKUP[@]}" --job documents
    unlink "$data"
    mkdir "$data"
    echo broken > "$stats"
    mkdir "$TEST_ROOT/bin"
    cat > "$TEST_ROOT/bin/mv" <<'SH'
#!/bin/bash
[[ $* != *statistics.json* ]] || exit 1
exec /bin/mv "$@"
SH
    chmod +x "$TEST_ROOT/bin/mv"
    PATH="$TEST_ROOT/bin:$PATH" "${BACKUP[@]}" --job documents
    [ "$(cat "$stats")" = broken ]
    timeout 45 flock "$data/statistics.lock" "${BACKUP[@]}" --job documents
    [ "$(cat "$stats")" = broken ]
    rm "$stats"
    PATH="$TEST_ROOT/bin:$PATH" "${BACKUP[@]}" --job documents
    [ ! -e "$stats" ]
    mv "$TEST_ROOT/src" "$TEST_ROOT/moved"
    run env PATH="$TEST_ROOT/bin:$PATH" "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
}

@test "bad optional settings warn without blocking the backup or trusting unsafe topic components" {
    yq -i '.mqtt.monitoring={"enabled":true,"instance_id":"a/+"} | .mqtt.homeassistant.enabled=true' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [[ $output == *mqtt.monitoring* && $output == *mqtt.homeassistant* ]]
}

start_service() {
    bash "$APP/entrypoint.sh" > "$TEST_ROOT/service.log" 2>&1 3>&- &
    service=$!
    wait_for_file "$BACKUP_RUN_DIR/scheduler.pid" || { cat "$TEST_ROOT/service.log"; return 1; }
    local i
    for ((i=0;i<50;i++)); do
        if bash "$APP/healthcheck.sh"; then return 0; fi
        sleep .1
    done
    return 1
}

stop_service() {
    kill "$service"
    wait "$service"
    service=
}

@test "startup initializes statistics and reconciles stale runs exactly once" {
    start_service
    jq -e '.instance.total_executions==0' "$stats"
    stop_service
    echo '{"status":"running","job":"documents","errors":[]}' > "$BACKUP_STATE_DIR/jobs/documents.json"
    start_service
    stop_service
    start_service
    jq -e '.instance.total_executions==1 and .jobs.documents.last_status=="interrupted" and
        .jobs.documents.last_exit_code==null' "$stats"
}

@test "publish-only monitoring delivers retained snapshots, expiring Discovery and exact cleanup" {
    : > "$TEST_ROOT/pass"
    mosquitto_passwd -b "$TEST_ROOT/pass" writer private
    mosquitto_passwd -b "$TEST_ROOT/pass" reader test
    cat > "$TEST_ROOT/acl" <<EOF
user writer
topic write #
user reader
topic read #
EOF
    cat > "$TEST_ROOT/broker" <<EOF
user $(id -un)
listener 18895 127.0.0.1
allow_anonymous false
password_file $TEST_ROOT/pass
acl_file $TEST_ROOT/acl
EOF
    mosquitto -c "$TEST_ROOT/broker" > "$TEST_ROOT/broker.log" 2>&1 3>&- &
    broker=$!
    local -a sub=(mosquitto_sub -p 18895 -u reader -P test -W 30)
    yq -i '.mqtt={"enabled":true,"host":"127.0.0.1","port":18895,"username_env":"TEST_USER",
       "password_env":"TEST_PASS","monitoring":{"enabled":true,"instance_id":"homelab","heartbeat_interval":10},
       "homeassistant":{"enabled":true}}' "$BACKUP_CONFIG"
    start_service
    local root=backupeverything/v1/homelab
    "${sub[@]}" -C 1 -t "$root/heartbeat" | jq -e '.online'
    "${sub[@]}" -C 1 -t "$root/storage/documents-mirror/state" | jq -e '.available and .free_bytes>0 and .backup_size_bytes==null'
    "${sub[@]}" -C 1 -t "$root/jobs/documents/state" | jq -e '.status=="never_run" and .next_execution!=null and .overdue==false'
    "${sub[@]}" -C 44 -t 'homeassistant/+/be_homelab/+/config' > "$TEST_ROOT/entities"
    jq -se 'length==44 and (map(.unique_id)|unique|length)==44 and
        all(.[]; .expire_after==30 and (.command_topic==null) and .value_template!=null) and
        any(.[]; .device_class=="duration" and .unit_of_measurement=="s") and
        any(.[]; .state_class=="total_increasing")' "$TEST_ROOT/entities"
    run grep -E "private|$TEST_ROOT" "$TEST_ROOT/entities"
    [ "$status" -eq 1 ]
    "${BACKUP[@]}" --job documents
    stop_service
    yq -i '.jobs[0].name="new" | .mqtt.homeassistant.enabled=false' "$BACKUP_CONFIG"
    start_service
    "${sub[@]}" -C 1 -t "$root/heartbeat" | jq -e '.online'
    run "${sub[@]}" -W 1 -v -C 1 -t 'homeassistant/+/be_homelab/+/config' -t "$root/jobs/documents/state" -t "$root/storage/documents-mirror/state"
    # Mosquitto 1.6 times out silently with exit 0. Version 2 uses 27.
    [[ ( $status == 0 && -z $output ) || ( $status == 27 && $output == 'Timed out' ) ]]
}

@test "concurrent transactions read the latest complete statistics under their own lock" {
    # Values used by the sourced statistics functions.
    # shellcheck disable=SC2034
    local LIB=$APP/lib DATA_DIR=$data CONFIG='{"jobs":[{"name":"documents"}]}' i pid
    local -a pids=()
    # shellcheck disable=SC1091
    source "$LIB/statistics.sh"
    for ((i=0;i<8;i++)); do
        statistics_transaction '{"job":"documents","status":"success"}' &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do wait "$pid"; done
    jq -e '.instance.successful_executions==8 and .jobs.documents.total_executions==8' "$stats"
}

@test "local archive inventory excludes partials, symlinks and foreign jobs" {
    local item=documents_2026-03-10_00-00-00_1234567890123456789_aabbccddeeff.tar.gz
    printf data > "$TEST_ROOT/out/$item"
    touch "$TEST_ROOT/out/$item.partial" "$TEST_ROOT/out/other_$item"
    ln -s "$item" "$TEST_ROOT/out/${item/aabbcc/000000}"
    jq -cn --arg path "$TEST_ROOT/out" '{id:"docs",owner:"documents",path:$path,reserve:0}' |
        bash "$APP/lib/storage.sh" | jq -e '.docs|.available and .capacity_bytes>0 and .count==1 and .backup_size_bytes==4'
    ln "$TEST_ROOT/out/$item" "$TEST_ROOT/linked"
    jq -cn --arg path "$TEST_ROOT/out" '{id:"docs",owner:"documents",path:$path,reserve:0}' |
        bash "$APP/lib/storage.sh" | jq -e '.docs|.count==1 and .backup_size_bytes==null'
}

@test "monitoring recovers after rejected authentication and cleans retired definitions only in its namespace" {
    : > "$TEST_ROOT/pass"
    mosquitto_passwd -b "$TEST_ROOT/pass" writer rejected
    mosquitto_passwd -b "$TEST_ROOT/pass" reader test
    cat > "$TEST_ROOT/broker" <<EOF
user $(id -un)
listener 18896 127.0.0.1
allow_anonymous false
password_file $TEST_ROOT/pass
EOF
    mosquitto -c "$TEST_ROOT/broker" > "$TEST_ROOT/broker.log" 2>&1 3>&- &
    broker=$!
    yq -i '.mqtt={"enabled":true,"host":"127.0.0.1","port":18896,"username_env":"TEST_USER",
       "password_env":"TEST_PASS","attempts":1,"timeout_seconds":1,
       "monitoring":{"enabled":true,"instance_id":"one","heartbeat_interval":10},
       "homeassistant":{"enabled":true}}' "$BACKUP_CONFIG"
    mkdir -p "$data"
    local gone=homeassistant/sensor/be_one/retired/config other=homeassistant/sensor/be_two/retired/config
    printf '["%s","%s"]\n' "$gone" "$other" > "$data/topics-one.json"
    start_service
    local topic
    for topic in "$gone" "$other"; do
        mosquitto_pub -p 18896 -u reader -P test -r -t "$topic" -m keep
    done
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [[ $output == *'MQTT publish failed'* ]]
    mosquitto_passwd -b "$TEST_ROOT/pass" writer private
    kill -HUP "$broker"
    local -a sub=(mosquitto_sub -p 18896 -u reader -P test -C 1)
    "${sub[@]}" -W 35 -t backupeverything/v1/one/heartbeat | jq -e '.online'
    "${sub[@]}" -W 3 -t backupeverything/v1/one/status | jq -e '.successful_executions==1 and .health=="healthy"'
    "${sub[@]}" -W 3 -t homeassistant/sensor/be_one/health/config | jq -e '.expire_after==30'
    [ "$("${sub[@]}" -W 3 -t "$other")" = keep ]
    run "${sub[@]}" -W 1 -v -t "$gone"
    [[ ( $status == 0 && -z $output ) || ( $status == 27 && $output == 'Timed out' ) ]]
}

@test "a stalled publisher times out and cannot hide a backup failure" {
    mkdir "$TEST_ROOT/bin"
    printf '#!/bin/bash\nexec sleep 60\n' > "$TEST_ROOT/bin/mosquitto_pub"
    chmod +x "$TEST_ROOT/bin/mosquitto_pub"
    yq -i '.mqtt={"enabled":true,"host":"broker","timeout_seconds":1,"attempts":1,
        "monitoring":{"enabled":true,"instance_id":"one"}}' "$BACKUP_CONFIG"
    mv "$TEST_ROOT/src" "$TEST_ROOT/moved"
    run env PATH="$TEST_ROOT/bin:$PATH" timeout 15 "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    jq -e '.jobs.documents.last_error=="SOURCE_NOT_FOUND"' "$stats"
}
