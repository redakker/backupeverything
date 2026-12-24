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

start_ssh_fixture() {
    export TMPDIR=$TEST_ROOT/tmp
    mkdir "$TEST_ROOT/remote" "$TEST_ROOT/bin" "$TMPDIR"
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
    ssh -o StrictHostKeyChecking=yes root@test-backup true || { cat "$TEST_ROOT/sshd.log" >&2; return 1; }
    export ARCHIVES=$TEST_ROOT/out/local-archives REMOTE_DESTINATION="root@test-backup:$TEST_ROOT/remote"
}

@test "verified SSH copies use strict host keys and independent remote retention" {
    start_ssh_fixture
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

@test "compressed SSH copies keep history remotely and remove temporary files on success and failure" {
    start_ssh_fixture
    yq -i '.defaults.archive.enabled=true |
        .jobs[0].copies = [{"name":"ssh","destination":strenv(REMOTE_DESTINATION),"retention_count":1}]' "$BACKUP_CONFIG"
    for _ in 1 2; do
        run "${BACKUP[@]}" --job documents
        [ "$status" -eq 0 ]
        [ ! -e "$TEST_ROOT/out/mirror.archives" ]
        [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
    done
    local archives=("$TEST_ROOT"/remote/*.tar.gz)
    [ "${#archives[@]}" -eq 1 ]
    tar -xOzf "${archives[0]}" "${TEST_ROOT#/}/src/documents/note.txt" | cmp - "$TEST_ROOT/src/documents/note.txt"
    : > "$TEST_ROOT/known_hosts"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 3 ]
    [ "$(read_state '.copies[0].status')" = failed ]
    [ "$(read_state '.errors[0].code')" = REMOTE_UNREACHABLE ]
    [ -f "${archives[0]}" ]
    [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
}

@test "plain SSH rsync sends only selected mirror entries and leaves remote archive history alone" {
    start_ssh_fixture
    mkdir -p "$TEST_ROOT/out/mirror" "$TEST_ROOT/remote/documents"
    touch "$TEST_ROOT/out/mirror/unrelated" "$TEST_ROOT/remote/documents/remote-only"
    touch "$TEST_ROOT/src/documents/excluded.tmp"
    local old="$TEST_ROOT/remote/documents_2025-01-01_00-00-00_1735689600000000000_0123456789ab.tar.gz"
    touch "$old" "${old/1735689600/1735689601}"
    yq -i '.jobs[0].preserve_path=false | .jobs[0].exclude=["*.tmp"] |
        .jobs[0].sources += [strenv(TEST_ROOT)+"/src/file with spaces"] |
        .jobs[0].copies = [{"name":"files","destination":strenv(REMOTE_DESTINATION),"compress":false,"retention_count":1}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    cmp "$TEST_ROOT/src/documents/note.txt" "$TEST_ROOT/remote/documents/note.txt"
    cmp "$TEST_ROOT/src/file with spaces" "$TEST_ROOT/remote/file with spaces"
    [ -f "$TEST_ROOT/remote/documents/remote-only" ]
    [ ! -e "$TEST_ROOT/remote/documents/excluded.tmp" ]
    [ ! -e "$TEST_ROOT/remote/unrelated" ]
    [ ! -e "$TEST_ROOT/out/mirror.archives" ]
    [ -f "$old" ]
    jq -e '.archive_size_bytes==null and .copies==[{"name":"files","status":"success"}]' "$BACKUP_STATE_DIR/jobs/documents.json"
}

@test "both SSH modes preview without writing, compressing or contacting the server" {
    yq -i '.jobs[0].copies=[{"name":"files","destination":"backup@invalid:/files","compress":false},
        {"name":"offsite","destination":"backup@invalid:/archives","compress":true}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents --dry-run
    [ "$status" -eq 0 ]
    [[ $output == *'Would rsync'*'backup@invalid:/files'* && $output == *'temporary'*'backup@invalid:/archives'* ]]
    [ ! -e "$TEST_ROOT/out/mirror" ]
    [ ! -e "$BACKUP_STATE_DIR" ]
}

@test "plain SSH delete stays in each mirrored directory and refuses symlink targets" {
    start_ssh_fixture
    local remote="$TEST_ROOT/remote$TEST_ROOT/src"
    mkdir -p "$remote/documents" "$TEST_ROOT/outside"
    touch "$remote/documents/old" "$remote/documents/keep.tmp" "$remote/sibling" "$TEST_ROOT/outside/keep"
    yq -i '.jobs[0].sync.delete=true | .jobs[0].exclude=["*.tmp"] |
        .jobs[0].sources += [strenv(TEST_ROOT)+"/src/file with spaces"] |
        .jobs[0].copies=[{"name":"files","destination":strenv(REMOTE_DESTINATION),"compress":false}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [ ! -e "$remote/documents/old" ]
    [ -f "$remote/documents/keep.tmp" ]
    [ -f "$remote/sibling" ]
    cmp "$TEST_ROOT/src/documents/note.txt" "$remote/documents/note.txt"
    cmp "$TEST_ROOT/src/file with spaces" "$remote/file with spaces"
    mv "$remote" "$remote.saved"
    ln -s "$TEST_ROOT/outside" "$remote"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 3 ]
    [ "$(read_state '.errors[0].code')" = DESTINATION_NOT_WRITABLE ]
    [ -f "$TEST_ROOT/outside/keep" ]
    [ ! -e "$TEST_ROOT/outside/documents" ]
}

@test "temporary compression failure still permits plain SSH copies and post commands" {
    start_ssh_fixture
    printf '#!/bin/sh\nexit 1\n' > "$TEST_ROOT/bin/tar"
    chmod +x "$TEST_ROOT/bin/tar"
    yq -i '.jobs[0].preserve_path=false | .jobs[0].post_commands=["touch "+strenv(TEST_ROOT)+"/post"] |
        .jobs[0].copies=[{"name":"zipped","destination":strenv(REMOTE_DESTINATION)},
        {"name":"files","destination":strenv(REMOTE_DESTINATION)+"-plain","compress":false}]' "$BACKUP_CONFIG"
    mkdir "$TEST_ROOT/remote-plain"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 3 ]
    [ "$(read_state '.errors[0].code')" = ARCHIVE_FAILED ]
    [ "$(read_state '.copies[0].status')" = failed ]
    [ "$(read_state '.copies[1].status')" = success ]
    cmp "$TEST_ROOT/src/documents/note.txt" "$TEST_ROOT/remote-plain/documents/note.txt"
    [ -f "$TEST_ROOT/post" ]
    [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
}

@test "interrupting SSH removes the verified private staging file and leaves the mirror" {
    mkdir "$TEST_ROOT/bin" "$TEST_ROOT/tmp"
    # Pause at the external SSH boundary after real compression and verification.
    cat > "$TEST_ROOT/bin/ssh" <<'SH'
#!/bin/sh
echo ready > "$TEST_ROOT/ssh-started"
exec sleep 60
SH
    chmod +x "$TEST_ROOT/bin/ssh"
    yq -i '.jobs[0].preserve_path=false |
        .jobs[0].copies=[{"name":"offsite","destination":"backup@invalid:/store"}]' "$BACKUP_CONFIG"
    TMPDIR="$TEST_ROOT/tmp" PATH="$TEST_ROOT/bin:$PATH" "${BACKUP[@]}" --job documents > "$TEST_ROOT/log" 2>&1 3>&- &
    TEST_JOB=$!
    wait_for_file "$TEST_ROOT/ssh-started"
    local staged=("$TEST_ROOT"/tmp/*/*.tar.gz) rc=0
    [ "$(stat -c %a "${staged[0]%/*}")" = 700 ]
    tar -xOzf "${staged[0]}" documents/note.txt | cmp - "$TEST_ROOT/src/documents/note.txt"
    kill -TERM "$TEST_JOB"
    wait "$TEST_JOB" || rc=$?
    TEST_JOB=
    [ "$rc" -eq 143 ]
    [ -z "$(find "$TEST_ROOT/tmp" -mindepth 1 -print -quit)" ]
    cmp "$TEST_ROOT/out/mirror/documents/note.txt" "$TEST_ROOT/src/documents/note.txt"
}

@test "editor retrieves a real loopback host key before requesting login" {
    start_ssh_fixture
    # Run the installed editor in native mode with the isolated fixture state.
    cp /usr/local/bin/backup-config "$TEST_ROOT/editor"
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    local fingerprint
    fingerprint=$(ssh-keygen -E sha256 -lf "$TEST_ROOT/host-key.pub" | awk '{print $2}')
    run bash "$TEST_ROOT/editor" --config "$BACKUP_CONFIG" <<< $'10\n2\nloop\n127.0.0.1\n22083\nbackupuser\ny\nn\n0\n0'
    [ "$status" -eq 0 ]
    [[ $output == *"$fingerprint"*'Continue with SSH setup'* ]]
    ssh-keygen -F '[127.0.0.1]:22083' -f "$BACKUP_STATE_DIR/data/ssh/loop/known_hosts" >/dev/null
    cmp "$TEST_ROOT/original" "$BACKUP_CONFIG"
}

@test "managed loopback SSH verifies both transfers, retention, host changes and missing credentials" {
    local state_dir="$TEST_ROOT/private state"
    local keys="$state_dir/data/ssh/loop"
    # Capture PATH before the fixture prepends its legacy SSH wrapper.
    local -a managed_job=(env "PATH=$PATH" "BACKUP_STATE_DIR=$state_dir" "${BACKUP[@]}" --job documents)
    start_ssh_fixture
    (umask 077; mkdir -p "$keys")
    cp "$TEST_ROOT/client-key" "$keys/id_ed25519"
    cp "$TEST_ROOT/client-key.pub" "$keys/id_ed25519.pub"
    printf '[127.0.0.1]:22083 %s\n' "$(cat "$TEST_ROOT/host-key.pub")" > "$keys/known_hosts"
    mkdir "$TEST_ROOT/plain"
    yq -i '.ssh_connections.loop={"host":"127.0.0.1","username":"root","port":22083} |
        .jobs[0].copies=[{"name":"archives","connection":"loop","destination":strenv(TEST_ROOT)+"/remote","retention_count":1},
        {"name":"files","connection":"loop","destination":strenv(TEST_ROOT)+"/plain","compress":false}]' "$BACKUP_CONFIG"
    for _ in 1 2; do
        run "${managed_job[@]}"
        [ "$status" -eq 0 ]
    done
    local archives=("$TEST_ROOT"/remote/*.tar.gz)
    [ "${#archives[@]}" -eq 1 ]
    tar -tzf "${archives[0]}" | grep 'note.txt'
    cmp "$TEST_ROOT/src/documents/note.txt" "$TEST_ROOT/plain$TEST_ROOT/src/documents/note.txt"
    printf '[127.0.0.1]:22083 %s\n' "$(cat "$keys/id_ed25519.pub")" > "$keys/known_hosts"
    run "${managed_job[@]}"
    [ "$status" -eq 3 ]
    [[ $output == *'host key verification failed'* ]]
    rm "$keys/known_hosts"
    run "${managed_job[@]}"
    [ "$status" -eq 3 ]
    [[ $output == *'trusted host key'* ]]
    rm "$keys/id_ed25519"
    run "${managed_job[@]}"
    [ "$status" -eq 3 ]
    [[ $output == *'private key'* ]]
    [ -s "${archives[0]}" ]
    run grep -ER 'PRIVATE KEY|AAAAC3NzaC1lZDI1NTE5' "$state_dir/logs" "$state_dir/jobs" "$state_dir/data/statistics.json"
    [ "$status" -eq 1 ]
}

@test "managed scheduled preflight uses the snapshot without prompts or credential leaks to reports and MQTT" {
    local keys=$BACKUP_STATE_DIR/data/ssh/vault
    (umask 077; mkdir -p "$keys" "$BACKUP_RUN_DIR" "$TEST_ROOT/bin")
    ssh-keygen -q -t ed25519 -N '' -f "$keys/id_ed25519"
    printf 'vault %s\n' "$(cat "$keys/id_ed25519.pub")" > "$keys/known_hosts"
    cat >> "$BACKUP_CONFIG" <<'YAML'
    copies: [{name: nightly, connection: vault, destination: /store, compress: false}]
ssh_connections:
  vault: {host: vault, username: backupuser}
mqtt: {enabled: true, host: broker}
YAML
    cat > "$TEST_ROOT/bin/ssh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$TEST_ROOT/args"
echo 'Permission denied (publickey). sensitive-server-diagnostic' >&2
exit 255
SH
    cat > "$TEST_ROOT/bin/mosquitto_pub" <<'SH'
#!/bin/sh
cat >> "$TEST_ROOT/messages"
SH
    chmod +x "$TEST_ROOT"/bin/*
    yq -o=json '.' "$BACKUP_CONFIG" | jq -ces --arg tz UTC -f "$APP/lib/config.jq" > "$BACKUP_RUN_DIR/config.json"
    printf '%s\n' "$BACKUP_CONFIG" > "$BACKUP_RUN_DIR/config.source"
    run env "PATH=$TEST_ROOT/bin:$PATH" "${BACKUP[@]}" --job documents --dry-run
    [ "$status" -eq 0 ]
    [[ $output != *'PRIVATE KEY'* && $output != *'AAAAC3Nza'* ]]
    [ ! -e "$TEST_ROOT/args" ] && [ ! -e "$TEST_ROOT/messages" ]
    yq -i '.ssh_connections.vault.host="other"' "$BACKUP_CONFIG"
    run env "PATH=$TEST_ROOT/bin:$PATH" "${BACKUP[@]}" --scheduled --job documents
    [ "$status" -eq 3 ]
    [[ $output == *'authentication failed'* && $output != *'sensitive-server'* ]]
    grep -F 'backupuser@vault' "$TEST_ROOT/args"
    grep -F 'BatchMode=yes' "$TEST_ROOT/args"
    grep -F "$keys/id_ed25519" "$TEST_ROOT/args"
    grep -F "$keys/known_hosts" "$TEST_ROOT/args"
    jq -es 'any(.[]; .status=="partial" and .errors[0].code=="COPY_FAILED")' "$TEST_ROOT/messages"
    run grep -ER 'sensitive-server|PRIVATE KEY|AAAAC3Nza|known_hosts|id_ed25519' \
        "$TEST_ROOT/messages" "$BACKUP_STATE_DIR/logs" "$BACKUP_STATE_DIR/jobs" "$BACKUP_RUN_DIR/config.json"
    [ "$status" -eq 1 ]
}

pull_fixture() {
    local keys=$BACKUP_STATE_DIR/data/ssh/loop
    local original_path=$PATH
    start_ssh_fixture
    rm "$TEST_ROOT/bin/ssh"
    export PATH=$TEST_ROOT/bin:$original_path
    (umask 077; mkdir -p "$keys")
    cp "$TEST_ROOT/client-key" "$keys/id_ed25519"
    cp "$TEST_ROOT/client-key.pub" "$keys/id_ed25519.pub"
    printf '[127.0.0.1]:22083 %s\n' "$(cat "$TEST_ROOT/host-key.pub")" > "$keys/known_hosts"
    cat >> "$BACKUP_CONFIG" <<YAML
    source_connection: loop
    preserve_path: false
    exclude: ['*.tmp']
    archive: {enabled: true, directory: $ARCHIVES, force: true, retention_count: 1}
ssh_connections:
  loop: {host: 127.0.0.1, port: 22083, username: root}
YAML
}

@test "offline pull validation and preview show the plan without touching data, SSH, hooks or statistics" {
    cat >> "$BACKUP_CONFIG" <<YAML
    source_connection: offline
    archive: {enabled: true, force: true, retention_count: 2}
    pre_commands: [{run_on: source, command: 'touch $TEST_ROOT/hidden-command'}]
    post_commands: [{run_on: destination, command: 'touch $TEST_ROOT/hidden-command'}]
ssh_connections:
  offline: {host: offline.invalid, username: reader}
YAML
    yq -i '.jobs[0].sources=["/missing remote"]' "$BACKUP_CONFIG"
    mkdir "$TEST_ROOT/bin"
    cat > "$TEST_ROOT/bin/ssh" <<'SH'
#!/bin/sh
touch "$TEST_ROOT/contacted"
exit 1
SH
    cp "$TEST_ROOT/bin/ssh" "$TEST_ROOT/bin/rsync"
    chmod +x "$TEST_ROOT"/bin/*
    export PATH=$TEST_ROOT/bin:$PATH
    "${BACKUP[@]}" --validate
    run "${BACKUP[@]}" --job documents --dry-run
    [ "$status" -eq 0 ]
    [[ $output == *'direction=pull'*'source_connection=offline'*'pre-command 1'*'source (SSH'*'post-command 1'*'destination (local)'* ]]
    [[ $output == *'Rsync preview'*'/missing remote'*'mirror/missing remote'*'tar.gz'*'keep 2'* ]]
    [[ $output != *hidden-command* && $output != *id_ed25519* ]]
    [ ! -e "$TEST_ROOT/hidden-command" ]
    [ ! -e "$TEST_ROOT/contacted" ]
    [ ! -e "$BACKUP_STATE_DIR" ]
    [ ! -e "$TEST_ROOT/out/mirror" ]
}

@test "managed pull uses literal paths, ordered hooks, incremental stats, scoped deletion and local history" {
    pull_fixture
    export REMOTE_TREE="$TEST_ROOT/src/reader's docs; \$(false)"
    mv "$TEST_ROOT/src/documents" "$REMOTE_TREE"
    printf ignore > "$REMOTE_TREE/ignore.tmp"
    cat > "$TEST_ROOT/hooks.yaml" <<YAML
pre_commands:
  - 'printf first > $TEST_ROOT/order'
  - run_on: source
    command: |
      test -n "\$SSH_CONNECTION" || exit 1
      printf second >> $TEST_ROOT/order
      printf sensitive-hook-output
post_commands:
  - {run_on: destination, command: 'test -z "\$SSH_CONNECTION" && printf third >> $TEST_ROOT/order'}
  - {run_on: source, command: 'test -n "\$SSH_CONNECTION" && printf fourth >> $TEST_ROOT/order'}
YAML
    unset SSH_CONNECTION
    yq -i ".jobs[0].sources=[strenv(REMOTE_TREE)] | .jobs[0].sync.delete=true |
        .jobs[0] *= load(\"$TEST_ROOT/hooks.yaml\")" "$BACKUP_CONFIG"
    local target="$TEST_ROOT/out/mirror/${REMOTE_TREE##*/}"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [ "$(cat "$TEST_ROOT/order")" = firstsecondthirdfourth ]
    [[ $output != *sensitive-hook-output* ]]
    cmp "$target/note.txt" "$REMOTE_TREE/note.txt"
    [ ! -e "$target/ignore.tmp" ]
    [ "$(read_state '.direction')" = pull ]
    [ "$(read_state '.source_connection')" = loop ]
    jq -e '.jobs.documents.last_transferred_bytes==14' "$BACKUP_STATE_DIR/data/statistics.json"
    touch "$target/remove" "$TEST_ROOT/out/mirror/unrelated"
    "${BACKUP[@]}" --job documents
    [ ! -e "$target/remove" ]
    [ -f "$TEST_ROOT/out/mirror/unrelated" ]
    local files=("$ARCHIVES"/*.tar.gz)
    [ "${#files[@]}" -eq 1 ]
    tar -xOzf "${files[0]}" -- "${REMOTE_TREE##*/}/note.txt" | cmp - "$REMOTE_TREE/note.txt"
    jq -e '.jobs.documents | .successful_executions==2 and .last_transferred_bytes==0' "$BACKUP_STATE_DIR/data/statistics.json"
}

@test "pull checks all sources, disk and required pre-commands before creating the mirror" {
    pull_fixture
    yq -i '.jobs[0].sources += [strenv(TEST_ROOT)+"/missing"]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = SOURCE_NOT_FOUND ]
    [ ! -e "$TEST_ROOT/out/mirror" ]
    yq -i '.jobs[0].sync.min_free_space_mb=1000000000' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = INSUFFICIENT_SPACE ]
    yq -i 'del(.jobs[0].sync) | .jobs[0].pre_commands=[{"run_on":"source","command":"exit 27"}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = PRE_COMMAND_FAILED ]
    [ ! -e "$TEST_ROOT/out/mirror" ]
    yq -i '.jobs[0].pre_commands=[{"run_on":"source","command":"sleep 5","timeout_seconds":1}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = COMMAND_TIMEOUT ]
    [ ! -e "$TEST_ROOT/out/mirror" ]
}

@test "failed transfer, continued pre-command and failed post-command preserve prior pull history" {
    pull_fixture
    "${BACKUP[@]}" --job documents
    local last original
    last=$(read_state .last_success_at)
    original=$(find "$ARCHIVES" -name '*.tar.gz')
    printf 'changed\n' > "$TEST_ROOT/src/documents/note.txt"
    yq -i '.jobs[0].post_commands=[{"run_on":"source","command":"touch "+strenv(TEST_ROOT)+"/post"}]' "$BACKUP_CONFIG"
    cat > "$TEST_ROOT/bin/rsync" <<'SH'
#!/usr/bin/env bash
printf incomplete > "${!#}/note.txt"
exit 23
SH
    chmod +x "$TEST_ROOT/bin/rsync"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = RSYNC_FAILED ]
    [ "$(cat "$TEST_ROOT/out/mirror/documents/note.txt")" = 'first version' ]
    [ ! -e "$TEST_ROOT/post" ]
    [ "$(find "$ARCHIVES" -type f)" = "$original" ]
    rm "$TEST_ROOT/bin/rsync"
    yq -i '.jobs[0].pre_commands=[{"run_on":"source","command":"exit 2","continue_on_error":true}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 3 ]
    [ -s "$original" ]
    [ -f "$TEST_ROOT/post" ]
    yq -i '.jobs[0].pre_commands=[] | .jobs[0].post_commands[0].command="exit 9"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = POST_COMMAND_FAILED ]
    [ "$(read_state .last_success_at)" = "$last" ]
    [ -s "$original" ]
    jq -e '.jobs.documents | .successful_executions==1 and .failed_executions==3 and
        .last_failed_execution!=null' "$BACKUP_STATE_DIR/data/statistics.json"
}

@test "pull classifies authentication, timeout and unreadable source failures without publishing server text" {
    pull_fixture
    yq -i '.mqtt={"enabled":true,"host":"broker"}' "$BACKUP_CONFIG"
    cat > "$TEST_ROOT/bin/mosquitto_pub" <<'SH'
#!/bin/sh
cat >> "$TEST_ROOT/messages"
SH
    cat > "$TEST_ROOT/bin/ssh" <<'SH'
#!/bin/sh
echo "Permission denied (publickey). private-diagnostic" >&2
exit "$SSH_RC"
SH
    chmod +x "$TEST_ROOT"/bin/*
    for rc in 255 124 44; do
        run env SSH_RC="$rc" "${BACKUP[@]}" --job documents
        [ "$status" -eq 1 ]
        [[ $output != *private-diagnostic* ]]
        case $rc in
            255) [[ $output == *'authentication failed'* ]] ;;
            124) [ "$(read_state '.errors[0].code')" = REMOTE_UNREACHABLE ] ;;
            44) [[ $output == *'readable'* ]] ;;
        esac
    done
    [ ! -e "$TEST_ROOT/out/mirror" ]
    jq -es 'any(.[]; .status=="failed" and .source_connection=="loop" and .errors[0].code=="REMOTE_UNREACHABLE")' "$TEST_ROOT/messages"
    run grep -ER 'private-diagnostic|PRIVATE KEY|known_hosts|id_ed25519' "$TEST_ROOT/messages" "$BACKUP_STATE_DIR/logs"
    [ "$status" -eq 1 ]
}

@test "push destination commands use the copy SSH host, source and legacy hooks stay local" {
    start_ssh_fixture
    unset SSH_CONNECTION
    cat >> "$BACKUP_CONFIG" <<YAML
    copies: [{name: remote, destination: "$REMOTE_DESTINATION", compress: false}]
    pre_commands:
      - {run_on: source, command: 'test -z "\$SSH_CONNECTION" && printf local > $TEST_ROOT/order'}
      - {run_on: destination, command: 'test -n "\$SSH_CONNECTION" && printf remote >> $TEST_ROOT/order'}
    post_commands: ['test -z "\$SSH_CONNECTION" && printf done >> $TEST_ROOT/order']
YAML
    "${BACKUP[@]}" --job documents
    [ "$(cat "$TEST_ROOT/order")" = localremotedone ]
}

@test "mixed jobs continue past an offline source and scheduled pulls reuse the validated snapshot" {
    pull_fixture
    cp -a "$BACKUP_STATE_DIR/data/ssh/loop" "$BACKUP_STATE_DIR/data/ssh/second"
    cat >> "$BACKUP_CONFIG" <<'YAML'
  unavailable: {host: missing.invalid, username: backup}
YAML
    yq -i '.ssh_connections.second=.ssh_connections.loop |
        .jobs[0].source_connection="unavailable" |
        .jobs += [
          {"name":"lab","schedule":"0 1 * * *","source_connection":"loop","sources":[strenv(TEST_ROOT)+"/src/documents"],
           "force":true,"destination":strenv(TEST_ROOT)+"/out/lab"},
          {"name":"lab2","schedule":"0 2 * * *","source_connection":"loop","sources":[strenv(TEST_ROOT)+"/src/others"],
           "force":true,"destination":strenv(TEST_ROOT)+"/out/lab2"},
          {"name":"vps","schedule":"0 3 * * *","source_connection":"second","sources":[strenv(TEST_ROOT)+"/src/documents"],
           "force":true,"destination":strenv(TEST_ROOT)+"/out/vps"},
          {"name":"local","schedule":"0 4 * * *","sources":[strenv(TEST_ROOT)+"/src/documents"],
           "force":true,"destination":strenv(TEST_ROOT)+"/out/local"},
          {"name":"push","schedule":"0 5 * * *","sources":[strenv(TEST_ROOT)+"/src/documents"],
           "force":true,"destination":strenv(TEST_ROOT)+"/out/push",
           "copies":[{"name":"send","connection":"loop","destination":strenv(TEST_ROOT)+"/remote","compress":false}]}
        ]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --all
    [ "$status" -eq 1 ]
    [ "$(read_state .status documents)" = failed ]
    for job in lab lab2 vps local push; do
        [ "$(read_state .status "$job")" = success ]
    done
    cmp "$TEST_ROOT/src/documents/note.txt" "$TEST_ROOT/remote$TEST_ROOT/src/documents/note.txt"
    mkdir -p "$BACKUP_RUN_DIR"
    yq -o=json '.' "$BACKUP_CONFIG" | jq -ces --arg tz UTC -f "$APP/lib/config.jq" > "$BACKUP_RUN_DIR/config.json"
    printf '%s\n' "$BACKUP_CONFIG" > "$BACKUP_RUN_DIR/config.source"
    printf 'jobs: []\n' > "$BACKUP_CONFIG"
    printf update > "$TEST_ROOT/src/documents/note.txt"
    "${BACKUP[@]}" --scheduled --job vps
    cmp "$TEST_ROOT/src/documents/note.txt" "$TEST_ROOT/out/vps$TEST_ROOT/src/documents/note.txt"
    jq -e '.jobs.vps.successful_executions==2 and .jobs.documents.failed_executions==1' "$BACKUP_STATE_DIR/data/statistics.json"
}

@test "pull checks space for the staged bytes again before updating the mirror" {
    pull_fixture
    # The first checks pass with a 0 MiB reserve, but a second copy of the
    # received 14-byte file cannot fit on this filesystem.
    cat > "$TEST_ROOT/bin/df" <<'SH'
#!/bin/sh
printf 'Avail IFree\n10 100\n'
SH
    chmod +x "$TEST_ROOT/bin/df"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = INSUFFICIENT_SPACE ]
    [ ! -e "$TEST_ROOT/out/mirror/documents/note.txt" ]
    [ -z "$(find "$TEST_ROOT/out/mirror" -name '.pull.*')" ]
    [ ! -e "$ARCHIVES" ]
}

@test "a remote dump created by a hook survives failed local archiving and is cleaned up only after success" {
    pull_fixture
    cat > "$TEST_ROOT/export.yaml" <<YAML
sources: [$TEST_ROOT/export]
pre_commands:
  - run_on: source
    command: |
      set -eu
      mkdir -p $TEST_ROOT/export
      test -f $TEST_ROOT/export/app.dump || printf dump > $TEST_ROOT/export/app.dump
post_commands:
  - run_on: source
    command: rm -f $TEST_ROOT/export/app.dump
YAML
    yq -i ".jobs[0] *= load(\"$TEST_ROOT/export.yaml\")" "$BACKUP_CONFIG"
    ln -s /bin/false "$TEST_ROOT/bin/tar"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = ARCHIVE_FAILED ]
    [ "$(cat "$TEST_ROOT/export/app.dump")" = dump ]
    cmp "$TEST_ROOT/export/app.dump" "$TEST_ROOT/out/mirror/export/app.dump"
    [ -z "$(find "$ARCHIVES" -type f)" ]
    unlink "$TEST_ROOT/bin/tar"
    "${BACKUP[@]}" --job documents
    [ ! -e "$TEST_ROOT/export/app.dump" ]
    local files=("$ARCHIVES"/*.tar.gz)
    [ "$(tar -xOzf "${files[0]}" export/app.dump)" = dump ]
    cp "$BACKUP_STATE_DIR/data/statistics.json" "$TEST_ROOT/before"
    "${BACKUP[@]}" --job documents --dry-run
    cmp "$TEST_ROOT/before" "$BACKUP_STATE_DIR/data/statistics.json"
    [ -s "${files[0]}" ]
    [ ! -e "$TEST_ROOT/export/app.dump" ]
}
