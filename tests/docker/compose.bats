#!/usr/bin/env bats

setup() {
    IMAGE=${BACKUP_TEST_IMAGE:-docker-backup:local}
    TEST_ROOT=$(mktemp -d)
    PROJECT=docker-backup-compose-${TEST_ROOT##*.}
    PROJECT=${PROJECT,,}
    BACKUP_FIXTURE_REPO=$(cd -- "$BATS_TEST_DIRNAME/../.." && pwd)
    export BACKUP_FIXTURE_REPO

    # Use the shipped bind options and change only the build context and fixture paths.
    # shellcheck disable=SC2016
    sed -e 's|context: \.$|context: "${BACKUP_FIXTURE_REPO}"|' \
        -e "s|/srv/docker-backup-demo|$TEST_ROOT|g" \
        "$BACKUP_FIXTURE_REPO/docker-compose.yaml" > "$TEST_ROOT/docker-compose.yaml"
    sed -e "s|/srv/docker-backup-demo|$TEST_ROOT|g" \
        -e 's|schedule: .*|schedule: "0 0 29 2 *"|' \
        "$BACKUP_FIXTURE_REPO/examples/minimal/config.yaml" > "$TEST_ROOT/config.yaml"
    mkdir -- "$TEST_ROOT/source"
    printf 'isolated Compose test data\n' > "$TEST_ROOT/source/sample.txt"
}

teardown() {
    compose down --volumes --rmi local >/dev/null 2>&1 || :
    # The fixture contains backup directories owned by the container user.
    docker run --rm --entrypoint find --mount "type=bind,src=$TEST_ROOT,dst=/fixture" \
        "$IMAGE" /fixture -mindepth 1 -delete || :
    rm -rf -- "${TEST_ROOT:?}"
}

compose() {
    docker compose -p "$PROJECT" -f "$TEST_ROOT/docker-compose.yaml" "$@"
}

await_health() {
    local i
    for ((i=0;i<60;i++)); do
        if compose exec -T backup /app/scripts/healthcheck.sh >/dev/null 2>&1; then return 0; fi
        sleep .25
    done
    compose logs backup
    return 1
}

@test "fresh Compose startup creates backup and log binds and preserves existing data on recreation" {
    [ ! -e "$TEST_ROOT/backups" ]
    [ ! -e "$TEST_ROOT/logs" ]

    run compose up -d --build
    [ "$status" -eq 0 ]
    await_health
    [ -d "$TEST_ROOT/backups" ]
    [ -d "$TEST_ROOT/logs" ]
    [ ! -e "$TEST_ROOT/backups/documents" ]

    compose exec -T backup backup --job documents
    mirror="/host$TEST_ROOT/backups/documents$TEST_ROOT/source/sample.txt"
    compose exec -T backup cmp "/host$TEST_ROOT/source/sample.txt" "$mirror"
    run compose exec -T backup find "/host$TEST_ROOT/logs" -name 'documents_*.log' -type f -print
    [ "$status" -eq 0 ]
    [[ $output == *documents_*.log ]]
    original=$(compose ps -q backup)
    last=$(compose exec -T backup jq -er '.last_success_at' /app/state/jobs/documents.json)
    rm -- "$TEST_ROOT/source/sample.txt"

    compose up -d --force-recreate
    await_health
    [ "$(compose ps -q backup)" != "$original" ]
    [ "$(compose exec -T backup cat "$mirror")" = 'isolated Compose test data' ]
    [ "$(compose exec -T backup jq -er '.last_success_at' /app/state/jobs/documents.json)" = "$last" ]
}

@test "Compose refuses a missing source bind without creating a source or container" {
    mv -- "$TEST_ROOT/source" "$TEST_ROOT/source.saved"
    run compose up -d --build
    [ "$status" -ne 0 ]
    [[ $output == *'bind source path does not exist'*"$TEST_ROOT/source"* ]]
    [ ! -e "$TEST_ROOT/source" ]
    [ -z "$(compose ps -a -q backup)" ]
}

@test "Compose refuses a missing configuration bind without creating a directory or container" {
    mv -- "$TEST_ROOT/config.yaml" "$TEST_ROOT/config.saved"
    run compose up -d --build
    [ "$status" -ne 0 ]
    [[ $output == *'bind source path does not exist'*"$TEST_ROOT/config.yaml"* ]]
    [ ! -e "$TEST_ROOT/config.yaml" ]
    [ -z "$(compose ps -a -q backup)" ]
}
