#!/usr/bin/env bats

setup() {
    IMAGE=${BACKUP_TEST_IMAGE:-docker-backup:local}
    TEST_ROOT=$(mktemp -d)
    CONTAINER=docker-backup-test-${TEST_ROOT##*.}
    STATE_VOLUME=$CONTAINER-state
    mkdir -p "$TEST_ROOT/source" "$TEST_ROOT/backups" "$TEST_ROOT/logs"
    printf 'isolated test data\n' > "$TEST_ROOT/source/sample.txt"
    cat > "$TEST_ROOT/config.yaml" <<'YAML'
logging:
  directory: /backup-logs
jobs:
  - name: documents
    schedule: "* * * * *"
    sources: [/srv/data]
    destination: /backups/documents
    force: true
YAML
    volumes=(
        --mount "type=bind,src=$TEST_ROOT/source,dst=/host/srv/data,readonly"
        --mount "type=bind,src=$TEST_ROOT/backups,dst=/host/backups"
        --mount "type=bind,src=$TEST_ROOT/logs,dst=/host/backup-logs"
        --mount "type=volume,src=$STATE_VOLUME,dst=/app/state"
        --mount "type=bind,src=$TEST_ROOT/config.yaml,dst=/app/config.yaml,readonly"
    )
}

teardown() {
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || :
    docker volume rm "$STATE_VOLUME" >/dev/null 2>&1 || :
    # Docker writes the private state as container root. Clean only this test's fixture.
    docker run --rm --entrypoint bash --mount "type=bind,src=$TEST_ROOT,dst=/fixture" \
        "$IMAGE" -c 'find /fixture -mindepth 1 -delete' || :
    rm -rf -- "${TEST_ROOT:?}"
}

await_health() {
    local i
    for ((i=0;i<60;i++)); do
        if docker exec "$CONTAINER" /app/scripts/healthcheck.sh >/dev/null 2>&1; then return 0; fi
        sleep .25
    done
    docker logs "$CONTAINER"
    return 1
}

check_mirror() {
    docker run --rm --entrypoint cmp --mount "type=bind,src=$TEST_ROOT,dst=/fixture,readonly" \
        "$IMAGE" /fixture/source/sample.txt "/fixture/backups/$1/srv/data/sample.txt"
}

@test "a read-only data mount leaves the backup and original statistics intact" {
    mkdir "$TEST_ROOT/readonly"
    printf 'unchanged\n' > "$TEST_ROOT/readonly/statistics.json"
    run docker run --rm "${volumes[@]}" --mount "type=bind,src=$TEST_ROOT/readonly,dst=/data,readonly" \
        "$IMAGE" backup --job documents
    [ "$status" -eq 0 ]
    [[ $output == *'Statistics unavailable'* ]]
    [ "$(cat "$TEST_ROOT/readonly/statistics.json")" = unchanged ]
    check_mirror documents
}

@test "SSH staging uses container tmp even with inherited archiving and no host archive mount" {
    cat >> "$TEST_ROOT/config.yaml" <<'YAML'
    copies:
      - name: offsite
        destination: backup@127.0.0.1:/store
defaults:
  archive:
    enabled: true
  sync:
    min_free_space_mb: 0
YAML
    # shellcheck disable=SC2016
    run docker run --rm --network none "${volumes[@]}" --entrypoint bash "$IMAGE" -c '
        backup --job documents
        rc=$?
        test -z "$(find /tmp -name "backupeverything.*" -print -quit)" || exit 1
        exit "$rc"'
    [ "$status" -eq 3 ]
    [[ $output == *'Archive verified and finalized: /tmp/'*REMOTE_UNREACHABLE* ]]
    [ ! -e "$TEST_ROOT/backups/documents.archives" ]
    check_mirror documents
}

@test "selective mounts support a real schedule, isolated failure, startup, manual CLI and recreation" {
    cat >> "$TEST_ROOT/config.yaml" <<'YAML'
  - name: missing
    schedule: "* * * * *"
    sources: [/srv/missing]
    destination: /backups/missing
    force: true
  - name: startup
    schedule: "0 0 29 2 *"
    run_on_startup: true
    sources: [/srv/data]
    destination: /backups/startup
    force: true
  - name: disabled
    schedule: "0 * * * *"
    enabled: false
    sources: [/srv/data]
    destination: /backups/disabled
YAML
    cp "$TEST_ROOT/config.yaml" "$TEST_ROOT/original.yaml"
    docker run -d --init --name "$CONTAINER" "${volumes[@]}" "$IMAGE"
    await_health
    check_mirror startup
    run docker exec "$CONTAINER" cat /app/run/crontab
    [ "$status" -eq 0 ]
    [[ $output == *'0 0 29 2 *'*'--job startup'* && $output != *'--job disabled'* ]]
    for ((i=0;i<75;i++)); do
        if docker exec "$CONTAINER" jq -e '.status == "success"' /app/state/jobs/documents.json >/dev/null 2>&1 &&
            docker exec "$CONTAINER" jq -e '.errors[0].code == "SOURCE_NOT_MOUNTED"' /app/state/jobs/missing.json >/dev/null 2>&1; then break; fi
        sleep 1
    done
    check_mirror documents
    docker exec "$CONTAINER" jq -e '.errors[0].code == "SOURCE_NOT_MOUNTED"' /app/state/jobs/missing.json
    [ ! -e "$TEST_ROOT/backups/missing" ]
    [ ! -e "$TEST_ROOT/backups/disabled" ]
    await_health

    printf 'jobs: [\n' > "$TEST_ROOT/config.yaml"
    run docker exec "$CONTAINER" backup --validate
    [ "$status" -eq 2 ]
    run docker exec "$CONTAINER" backup --job documents --dry-run
    [ "$status" -eq 0 ]
    [[ $output == *'Dry run'* ]]
    run docker exec "$CONTAINER" backup --job documents
    [ "$status" -eq 0 ]
    last=$(docker exec "$CONTAINER" jq -er '.last_success_at' /app/state/jobs/documents.json)
    sed '0,/\* \* \* \* \*/s//0 0 29 2 */' "$TEST_ROOT/original.yaml" > "$TEST_ROOT/config.yaml"
    docker restart -t 10 "$CONTAINER"
    await_health
    [ "$(docker exec "$CONTAINER" jq -er '.last_success_at' /app/state/jobs/documents.json)" = "$last" ]
    docker stop -t 10 "$CONTAINER"
    [ "$(docker inspect -f '{{.State.ExitCode}}' "$CONTAINER")" -eq 0 ]
    docker rm "$CONTAINER"

    # Recreate with no imminent documents run. The state survives because only the
    # container is replaced, and a stale running marker is reconciled on startup.
    docker run --rm --entrypoint bash --mount "type=volume,src=$STATE_VOLUME,dst=/fixture" "$IMAGE" \
        -c 'jq ".status=\"running\"" /fixture/jobs/documents.json > /fixture/edit && mv /fixture/edit /fixture/jobs/documents.json'
    docker run -d --init --name "$CONTAINER" "${volumes[@]}" "$IMAGE"
    await_health
    [ "$(docker exec "$CONTAINER" jq -er '.last_success_at' /app/state/jobs/documents.json)" = "$last" ]
    docker exec "$CONTAINER" jq -e '.status == "failed" and .errors[0].code == "JOB_INTERRUPTED"' /app/state/jobs/documents.json
}

@test "a full host mapping works against an isolated read-only filesystem fixture" {
    mkdir -p "$TEST_ROOT/host/srv/data" "$TEST_ROOT/host/backups" "$TEST_ROOT/host/backup-logs"
    cp "$TEST_ROOT/source/sample.txt" "$TEST_ROOT/host/srv/data/"
    run docker run --rm \
        --mount "type=bind,src=$TEST_ROOT/host,dst=/host,readonly" \
        --mount "type=bind,src=$TEST_ROOT/backups,dst=/host/backups" \
        --mount "type=bind,src=$TEST_ROOT/logs,dst=/host/backup-logs" \
        --mount "type=bind,src=$TEST_ROOT/config.yaml,dst=/app/config.yaml,readonly" \
        "$IMAGE" backup --all
    [ "$status" -eq 0 ]
    check_mirror documents
}

@test "backup hooks can use the host Docker socket for version and exec" {
    [ -S /var/run/docker.sock ] || skip 'requires a local Docker socket'
    sed -i 's/^    schedule:.*/    schedule: "0 0 29 2 *"/' "$TEST_ROOT/config.yaml"
    cat >> "$TEST_ROOT/config.yaml" <<YAML
    pre_commands:
      - |
        set -e
        docker version --format '{{.Server.APIVersion}}'
        printf 'socket hook ran\n' | docker exec -i --user 0 $CONTAINER sh -c 'cat'
YAML
    docker run -d --init --name "$CONTAINER" "${volumes[@]}" \
        --mount type=bind,src=/var/run/docker.sock,dst=/var/run/docker.sock,readonly "$IMAGE"
    await_health
    run docker exec "$CONTAINER" backup --job documents
    [ "$status" -eq 0 ]
    [[ $output == *'socket hook ran'* ]]
    check_mirror documents
}

@test "missing and read-only destination mounts fail without writing a mirror" {
    local -a common=("${volumes[0]}" "${volumes[1]}" "${volumes[4]}" "${volumes[5]}" "${volumes[6]}" "${volumes[7]}" "${volumes[8]}" "${volumes[9]}")
    run docker run --rm "${common[@]}" "$IMAGE" backup --job documents
    [ "$status" -eq 1 ]
    [[ $output == *DESTINATION_NOT_MOUNTED* ]]
    run docker run --rm "${common[@]}" --mount "type=bind,src=$TEST_ROOT/backups,dst=/host/backups,readonly" \
        "$IMAGE" backup --job documents
    [ "$status" -eq 1 ]
    [[ $output == *DESTINATION_NOT_WRITABLE* ]]
    [ ! -e "$TEST_ROOT/backups/documents" ]
}

@test "same-filesystem bind aliases cannot bypass recursive backup validation" {
    run docker run --rm "${volumes[0]}" "${volumes[1]}" \
        --mount "type=bind,src=$TEST_ROOT/source,dst=/host/backups" \
        "${volumes[@]:4}" "$IMAGE" backup --job documents
    [ "$status" -eq 1 ]
    [[ $output == *'mapped paths overlap'* ]]
    [ ! -e "$TEST_ROOT/source/documents" ]
}

@test "an external bind without the correct sentinel is rejected" {
    sed '/destination:/a\    required_mount: /backups\n    sentinel:\n      path: /backups/.fixture-sentinel\n      value: fixture-external' \
        "$TEST_ROOT/config.yaml" > "$TEST_ROOT/edited.yaml"
    cp "$TEST_ROOT/edited.yaml" "$TEST_ROOT/config.yaml"
    run docker run --rm "${volumes[@]}" "$IMAGE" backup --job documents
    [ "$status" -eq 1 ]
    [[ $output == *MOUNT_NOT_AVAILABLE* ]]
    [ ! -e "$TEST_ROOT/backups/documents" ]
    printf 'fixture-external\n' > "$TEST_ROOT/backups/.fixture-sentinel"
    run docker run --rm "${volumes[@]}" "$IMAGE" backup --job documents
    [ "$status" -eq 0 ]
    check_mirror documents
}

@test "SSH setup points out a configurator started without networking" {
    mkdir "$TEST_ROOT/data"
    cp "$TEST_ROOT/config.yaml" "$TEST_ROOT/original"
    run docker run --rm -i --network none -v "$TEST_ROOT:/config" -v "$TEST_ROOT/data:/data" \
        --read-only --tmpfs /tmp --entrypoint /usr/local/bin/backup-config "$IMAGE" \
        <<< $'10\n2\noffsite\n192.0.2.1\n\nbackupuser\n0\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'192.0.2.1:22'*'network_mode: none'* && $output != *'Continue with SSH setup'* ]]
    cmp "$TEST_ROOT/original" "$TEST_ROOT/config.yaml"
}

@test "image-only editor and backup containers share managed keys on the existing data bind" {
    mkdir "$TEST_ROOT/data" "$TEST_ROOT/bin"
    touch "$TEST_ROOT/args"
    cat > "$TEST_ROOT/bin/ssh-keyscan" <<'SH'
#!/bin/sh
printf 'vault %s\n' "$(cat /fixture/server.pub)"
SH
    cat > "$TEST_ROOT/bin/ssh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" | tr '\n' ' ' >> /fixture/args
printf '\n' >> /fixture/args
# Let the image's real ssh-copy-id check for a new key and send it over stdin.
case "$*" in
    *' exit') echo 'Permission denied (publickey).' >&2; exit 255 ;;
    *authorized_keys*)
        cmp -s /data/ssh/offsite/id_ed25519.pub - || exit 1
        touch /fixture/installed ;;
    *' preflight '*) exit 43 ;;
esac
SH
    chmod +x "$TEST_ROOT"/bin/*
    local -a shared=(--network none -v "$TEST_ROOT:/fixture" -v "$TEST_ROOT/data:/data"
        -e PATH=/fixture/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin)
    docker run --rm --network none -v "$TEST_ROOT:/fixture" "$IMAGE" ssh-keygen -q -t ed25519 -N '' -f /fixture/server
    run docker run --rm -i "${shared[@]}" -v "$TEST_ROOT:/config" --read-only --tmpfs /tmp \
        --entrypoint /usr/local/bin/backup-config "$IMAGE" <<< $'10\n2\noffsite\nvault\n\nbackupuser\ny\ny\n0\n6\n1\n11\na\n2\nnightly\n1\n/store\n0\n0\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'Passwordless SSH authentication verified'*'Configuration saved'* ]]
    [ -f "$TEST_ROOT/installed" ]
    grep 'authorized_keys' "$TEST_ROOT/args" | grep -F -- '-F /dev/null' |
        grep -F 'StrictHostKeyChecking=yes' | grep -F '/data/ssh/offsite/known_hosts'
    run docker run --rm "${shared[@]}" "${volumes[@]}" "$IMAGE" backup --job documents
    [ "$status" -eq 3 ]
    [[ $output == *DESTINATION_NOT_WRITABLE* ]]
    grep ' preflight ' "$TEST_ROOT/args" | grep -F '/data/ssh/offsite/id_ed25519' |
        grep -F '/data/ssh/offsite/known_hosts' | grep -F 'backupuser@vault'
    check_mirror documents
}
