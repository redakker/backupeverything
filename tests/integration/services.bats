#!/usr/bin/env bats

load '../fixtures/common.bash'

setup() {
    TMPDIR=/root setup_fixture
    export TEST_ROOT OTHER_SOURCE="$TEST_ROOT/src/others" OTHER_DEST="$TEST_ROOT/out/other"
    TEST_SERVER=
    TEST_JOB=
}

teardown() {
    if [[ -n $TEST_JOB ]]; then kill -TERM "$TEST_JOB" 2>/dev/null || :; wait "$TEST_JOB" 2>/dev/null || :; fi
    if [[ -n $TEST_SERVER ]]; then kill -TERM "$TEST_SERVER" 2>/dev/null || :; wait "$TEST_SERVER" 2>/dev/null || :; fi
    teardown_fixture
}

@test "duplicate lock, interrupted rsync and release preserve last successful state" {
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    last=$(read_state '.last_success_at')
    mkdir "$TEST_ROOT/bin"
    cat > "$TEST_ROOT/bin/rsync" <<'SH'
#!/usr/bin/env bash
printf waiting > "$TEST_ROOT/rsync-started"
exec sleep 60
SH
    chmod +x "$TEST_ROOT/bin/rsync"
    export TEST_ROOT
    PATH="$TEST_ROOT/bin:$PATH" "${BACKUP[@]}" --job documents > "$TEST_ROOT/first.log" 2>&1 3>&- &
    TEST_JOB=$!
    wait_for_file "$TEST_ROOT/rsync-started"
    [ "$(read_state '.status')" = running ]
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 4 ]
    [[ $output == *JOB_ALREADY_RUNNING* ]]
    [ "$(read_state '.status')" = running ]
    kill -TERM "$TEST_JOB"
    rc=0
    wait "$TEST_JOB" || rc=$?
    TEST_JOB=
    [ "$rc" -eq 143 ]
    jq -e '.jobs.documents | .last_exit_code==143 and .last_status=="interrupted" and .total_executions==2' \
        "$BACKUP_STATE_DIR/data/statistics.json"
    [ "$(read_state '.errors[0].code')" = JOB_INTERRUPTED ]
    [ "$(read_state '.last_success_at')" = "$last" ]
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
}

@test "default lock queues independent jobs and rejects duplicates already queued" {
    # shellcheck disable=SC2016
    yq -i '.jobs[0].pre_commands = ["echo ready > \"$TEST_ROOT/held\"; while [[ ! -e \"$TEST_ROOT/release\" ]]; do sleep .1; done"] |
        .jobs += [{"name":"other","schedule":"0 4 * * 0","sources":[strenv(OTHER_SOURCE)],
        "destination":strenv(OTHER_DEST),"force":true}]' "$BACKUP_CONFIG"
    "${BACKUP[@]}" --job documents > "$TEST_ROOT/job.log" 2>&1 3>&- &
    TEST_JOB=$!
    wait_for_file "$TEST_ROOT/held"
    "${BACKUP[@]}" --job other > "$TEST_ROOT/other.log" 2>&1 3>&- &
    other=$!
    for ((i=0;i<100;i++)); do
        if [[ -f $BACKUP_STATE_DIR/locks/job-other.lock ]] && ! flock -n "$BACKUP_STATE_DIR/locks/job-other.lock" true; then break; fi
        sleep .1
    done
    run "${BACKUP[@]}" --job other
    [ "$status" -eq 4 ]
    [ ! -e "$OTHER_DEST" ]
    touch "$TEST_ROOT/release"
    wait "$TEST_JOB"
    TEST_JOB=
    wait "$other"
    [ "$(read_state '.status' other)" = success ]
}

@test "parallel jobs finish independently while persisting both job reports" {
    # shellcheck disable=SC2016
    yq -i '.scheduler.parallel_jobs = true |
        .jobs[0].pre_commands = ["echo ready > \"$TEST_ROOT/held\"; while [[ ! -e \"$TEST_ROOT/release\" ]]; do sleep .1; done"] |
        .jobs += [{"name":"other","schedule":"0 4 * * 0","sources":[strenv(OTHER_SOURCE)],
        "destination":strenv(OTHER_DEST),"force":true}]' "$BACKUP_CONFIG"
    "${BACKUP[@]}" --job documents > "$TEST_ROOT/job.log" 2>&1 3>&- &
    TEST_JOB=$!
    wait_for_file "$TEST_ROOT/held"
    run "${BACKUP[@]}" --job other
    [ "$status" -eq 0 ]
    [ "$(read_state '.status' other)" = success ]
    [ "$(read_state '.status')" = running ]
    touch "$TEST_ROOT/release"
    wait "$TEST_JOB"
    TEST_JOB=
    [ "$(read_state '.status')" = success ]
    jq -e '.instance.successful_executions==2' "$BACKUP_STATE_DIR/data/statistics.json"
}

@test "MQTT publishes authenticated retained job and combined status payloads" {
    export FIXTURE_USER=tester FIXTURE_PASSWORD='only a test password'
    : > "$TEST_ROOT/passwords"
    mosquitto_passwd -b "$TEST_ROOT/passwords" "$FIXTURE_USER" "$FIXTURE_PASSWORD"
    cat > "$TEST_ROOT/broker.conf" <<CONF
user $(id -un)
listener 18893 127.0.0.1
allow_anonymous false
password_file $TEST_ROOT/passwords
CONF
    mosquitto -c "$TEST_ROOT/broker.conf" > "$TEST_ROOT/broker.log" 2>&1 3>&- &
    TEST_SERVER=$!
    for ((i=0;i<30;i++)); do
        if mosquitto_pub -p 18893 -u "$FIXTURE_USER" -P "$FIXTURE_PASSWORD" -t fixture/ready -n 2>/dev/null; then break; fi
        sleep .1
    done
    export NEVER_SOURCE="$TEST_ROOT/src/others" NEVER_DEST="$TEST_ROOT/out/pending"
    yq -i '.mqtt = {"enabled":true,"host":"127.0.0.1","port":18893,"topic":"fixture/backup",
        "username_env":"FIXTURE_USER","password_env":"FIXTURE_PASSWORD","timeout_seconds":2,"attempts":1} |
        .jobs += [{"name":"pending","schedule":"0 4 * * 0","sources":[strenv(NEVER_SOURCE)],
        "destination":strenv(NEVER_DEST)}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [[ $output != *"$FIXTURE_PASSWORD"* && $output != *'MQTT publish failed'* ]]
    local -a sub=(mosquitto_sub -p 18893 -u "$FIXTURE_USER" -P "$FIXTURE_PASSWORD" -W 3 -C 1)
    run "${sub[@]}" -t fixture/backup/jobs/documents
    [ "$status" -eq 0 ]
    jq -e '.status == "success" and (.last_success_at | type == "string") and .archive_size_bytes == null' <<< "$output"
    run "${sub[@]}" -t fixture/backup/status
    [ "$status" -eq 0 ]
    jq -e '.status == "pending" and (.jobs|map(.status) == ["success","never_run"])' <<< "$output"
}

@test "MQTT unavailability is logged without failing successful backups" {
    yq -i '.mqtt = {"enabled":true,"host":"127.0.0.1","port":18894,"timeout_seconds":1,"attempts":1}' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [[ $output == *'MQTT publish failed'* ]]
    [ "$(read_state '.status')" = success ]
}

@test "MQTT uses the configured CA and rejects a broker hostname mismatch" {
    export BROKER_CA=$TEST_ROOT/ca.pem SECRET_USER=$TEST_ROOT/mqtt-user SECRET_PASSWORD=$TEST_ROOT/mqtt-password
    printf 'tester\n' > "$SECRET_USER"
    printf 'fixture TLS password\n' > "$SECRET_PASSWORD"
    : > "$TEST_ROOT/passwords"
    mosquitto_passwd -b "$TEST_ROOT/passwords" tester 'fixture TLS password'
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=localhost' \
        -addext 'subjectAltName=DNS:localhost' -keyout "$TEST_ROOT/key.pem" -out "$BROKER_CA" >/dev/null 2>&1
    cat > "$TEST_ROOT/broker.conf" <<CONF
user $(id -un)
listener 18895 127.0.0.1
allow_anonymous false
password_file $TEST_ROOT/passwords
cafile $BROKER_CA
certfile $BROKER_CA
keyfile $TEST_ROOT/key.pem
CONF
    mosquitto -c "$TEST_ROOT/broker.conf" > "$TEST_ROOT/broker.log" 2>&1 3>&- &
    TEST_SERVER=$!
    for ((i=0;i<30;i++)); do
        if timeout 1s mosquitto_pub -h localhost -p 18895 --cafile "$BROKER_CA" -u tester -P 'fixture TLS password' \
            -t fixture/ready -n 2>/dev/null; then break; fi
        sleep .1
    done
    yq -i '.mqtt = {"enabled":true,"host":"localhost","port":18895,"topic":"fixture/tls",
        "username_file":strenv(SECRET_USER),"password_file":strenv(SECRET_PASSWORD),
        "tls":{"enabled":true,"ca_file":strenv(BROKER_CA)},"attempts":1,"timeout_seconds":2}' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [[ $output != *'MQTT publish failed'* ]]
    run timeout 5s mosquitto_sub -h localhost -p 18895 --cafile "$BROKER_CA" -u tester -P 'fixture TLS password' \
        -W 3 -C 1 -t fixture/tls/jobs/documents
    [ "$status" -eq 0 ]
    jq -e '.status == "success"' <<< "$output"
    yq -i '.mqtt.host = "127.0.0.1"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [[ $output == *'MQTT publish failed'* ]]
}

@test "verified SSH copies use strict host keys and independent remote retention" {
    mkdir "$TEST_ROOT/remote" "$TEST_ROOT/bin"
    mkdir -p /run/sshd
    ssh-keygen -q -t ed25519 -N '' -f "$TEST_ROOT/host-key"
    ssh-keygen -q -t ed25519 -N '' -f "$TEST_ROOT/client-key"
    printf 'fixture-host %s\n' "$(cat "$TEST_ROOT/host-key.pub")" > "$TEST_ROOT/known_hosts"
    cat > "$TEST_ROOT/sshd.conf" <<CONF
Port 22083
ListenAddress 127.0.0.1
HostKey $TEST_ROOT/host-key
AuthorizedKeysFile $TEST_ROOT/client-key.pub
PermitRootLogin prohibit-password
StrictModes yes
PasswordAuthentication no
UsePAM yes
PidFile $TEST_ROOT/sshd.pid
Subsystem sftp internal-sftp
CONF
    /usr/sbin/sshd -D -e -f "$TEST_ROOT/sshd.conf" > "$TEST_ROOT/sshd.log" 2>&1 3>&- &
    TEST_SERVER=$!
    export FIXTURE_SSH=$TEST_ROOT/ssh.conf
    cat > "$FIXTURE_SSH" <<CONF
Host test-backup
    HostName 127.0.0.1
    Port 22083
    HostKeyAlias fixture-host
    UserKnownHostsFile $TEST_ROOT/known_hosts
    IdentityFile $TEST_ROOT/client-key
    IdentitiesOnly yes
CONF
    cat > "$TEST_ROOT/bin/ssh" <<'SH'
#!/bin/sh
exec /usr/bin/ssh -F "$FIXTURE_SSH" "$@"
SH
    chmod +x "$TEST_ROOT/bin/ssh"
    export PATH=$TEST_ROOT/bin:$PATH
    for ((i=0;i<30;i++)); do
        if ssh -o StrictHostKeyChecking=yes root@test-backup true 2>/dev/null; then break; fi
        sleep .1
    done
    run ssh -o StrictHostKeyChecking=yes root@test-backup true
    if [[ $status != 0 ]]; then cat "$TEST_ROOT/sshd.log" >&2; return 1; fi
    export ARCHIVES=$TEST_ROOT/out/local-archives REMOTE_DESTINATION="root@test-backup:$TEST_ROOT/remote"
    export LOCAL_COPY=$TEST_ROOT/out/independent
    yq -i '.jobs[0].archive = {"enabled":true,"directory":strenv(ARCHIVES),"retention_count":3,"force":true} |
        .jobs[0].copies = [{"name":"ssh","destination":strenv(REMOTE_DESTINATION),"retention_count":1},
        {"name":"local","destination":strenv(LOCAL_COPY),"retention_count":2,"force":true}]' "$BACKUP_CONFIG"
    for _ in 1 2; do
        run "${BACKUP[@]}" --job documents
        [ "$status" -eq 0 ]
    done
    local archives=("$TEST_ROOT"/remote/*.tar.gz)
    [ "${#archives[@]}" -eq 1 ]
    cmp "${archives[0]}" "$ARCHIVES/${archives[0]##*/}"
    mkdir "$TEST_ROOT/restored"
    scp -F "$FIXTURE_SSH" -o BatchMode=yes -o StrictHostKeyChecking=yes \
        "root@test-backup:${archives[0]}" "$TEST_ROOT/restored/"
    cmp "$TEST_ROOT/restored/${archives[0]##*/}" "$ARCHIVES/${archives[0]##*/}"
    : > "$TEST_ROOT/known_hosts"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 3 ]
    [ "$(read_state '.errors[0].code')" = REMOTE_UNREACHABLE ]
    [ -f "${archives[0]}" ]
    [ "$(read_state '.copies[] | select(.name=="local") | .status')" = success ]
}
