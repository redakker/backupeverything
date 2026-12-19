#!/usr/bin/env bats

setup() {
    IMAGE=${BACKUP_TEST_IMAGE:-docker-backup:local}
    TEST_ROOT=$(mktemp -d)
    PROJECT=docker-backup-compose-${TEST_ROOT##*.}
    PROJECT=${PROJECT,,}
    REPO=$(cd -- "$BATS_TEST_DIRNAME/../.." && pwd)
    CHECKOUT="$TEST_ROOT/checkout with spaces"
    SCOPE="$TEST_ROOT/selected host root"
    mkdir -p -- "$CHECKOUT" "$SCOPE/srv/source" "$SCOPE/backup"
    cp -- "$REPO/docker-compose.yaml" "$REPO/Dockerfile" "$REPO/backupeverything-config.sh" "$REPO/.dockerignore" "$CHECKOUT/"
    cp -R -- "$REPO/scripts" "$CHECKOUT/"
    printf "BACKUP_HOST_ROOT='%s'\n" "$SCOPE" > "$CHECKOUT/.env"
    printf 'isolated Compose test data\n' > "$SCOPE/srv/source/sample.txt"
    printf 'outside scope\n' > "$TEST_ROOT/private"
    cat > "$CHECKOUT/config.yaml" <<'YAML'
jobs:
  - name: documents
    schedule: "0 0 29 2 *"
    sources: [/srv/source]
    destination: /backup/documents
YAML
}

teardown() {
    compose down --volumes --rmi local >/dev/null 2>&1 || :
    docker run --rm --entrypoint find --mount "type=bind,src=$TEST_ROOT,dst=/fixture" \
        "$IMAGE" /fixture -mindepth 1 -delete || :
    rm -rf -- "${TEST_ROOT:?}"
}

compose() (
    cd -- "$CHECKOUT" || exit 1
    unset BACKUP_HOST_ROOT BACKUP_CONFIG_DIR
    docker compose -p "$PROJECT" "$@"
)

await_health() {
    local i
    for ((i=0;i<60;i++)); do
        if compose exec -T backup /app/scripts/healthcheck.sh >/dev/null 2>&1; then return 0; fi
        sleep .25
    done
    compose logs backup
    return 1
}

@test "Compose defaults to / and keeps /host as the target when the bind is narrowed" {
    run compose config --format json
    [ "$status" -eq 0 ]
    jq -e --arg scope "$SCOPE" --arg data "$CHECKOUT/data" '.services.backup.volumes |
        any(.[]; .source==$scope and .target=="/host") and
        any(.[]; .source==$data and .target=="/data")' <<< "$output"
    mv -- "$CHECKOUT/.env" "$CHECKOUT/env.saved"
    run compose config
    [ "$status" -eq 0 ]
    [[ $output == *$'source: /\n'*'target: /host'* ]]
}

@test "the same YAML paths resolve under the configured host root and data survives recreation" {
    mkdir -- "$SCOPE/backup/documents"
    run compose up -d
    [ "$status" -eq 0 ]
    await_health
    compose exec -T backup test ! -e /host/private
    compose exec -T backup backup --job documents
    mirror=/host/backup/documents/srv/source/sample.txt
    compose exec -T backup cmp /host/srv/source/sample.txt "$mirror"
    compose exec -T backup sh -c 'test -f /app/state/logs/documents_*.log'
    original=$(compose ps -q backup)
    last=$(compose exec -T backup jq -er '.last_success_at' /app/state/jobs/documents.json)
    rm -- "$SCOPE/srv/source/sample.txt"

    compose up -d --force-recreate
    await_health
    [ "$(compose ps -q backup)" != "$original" ]
    compose exec -T backup jq -e '.instance.successful_executions==1' /data/statistics.json
    [ "$(compose exec -T backup cat "$mirror")" = 'isolated Compose test data' ]
    [ "$(compose exec -T backup jq -er '.last_success_at' /app/state/jobs/documents.json)" = "$last" ]
}

@test "a missing destination needs force and a missing source still fails with force" {
    run compose run --build --rm -T backup backup --job documents
    [ "$status" -eq 1 ]
    [[ $output == *DESTINATION_NOT_FOUND* ]]
    [ ! -e "$SCOPE/backup/documents" ]

    printf '    force: true\n' >> "$CHECKOUT/config.yaml"
    mv -- "$SCOPE/srv/source" "$SCOPE/srv/source.saved"
    run compose run --rm -T backup backup --job documents
    [ "$status" -eq 1 ]
    [[ $output == *SOURCE_NOT_FOUND* ]]
    [ ! -e "$SCOPE/srv/source" ]
    [ ! -e "$SCOPE/backup/documents" ]

    mv -- "$SCOPE/srv/source.saved" "$SCOPE/srv/source"
    run compose run --rm -T backup backup --job documents
    [ "$status" -eq 0 ]
    docker run --rm --entrypoint cmp --mount "type=bind,src=$SCOPE,dst=/fixture,readonly" \
        "$IMAGE" /fixture/srv/source/sample.txt /fixture/backup/documents/srv/source/sample.txt
}

@test "Compose refuses a missing configuration bind without creating a directory or container" {
    mv -- "$CHECKOUT/config.yaml" "$CHECKOUT/config.saved"
    run compose up -d --build
    [ "$status" -ne 0 ]
    [[ $output == *'bind source path does not exist'*"$CHECKOUT/config.yaml"* ]]
    [ ! -e "$CHECKOUT/config.yaml" ]
    [ -z "$(compose ps -a -q backup)" ]
}
