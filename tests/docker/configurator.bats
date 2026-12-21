#!/usr/bin/env bats

setup() {
    image=${BACKUP_TEST_IMAGE:-docker-backup:local}
    project="editor-${BATS_TEST_TMPDIR##*/}-$BASHPID"
    deploy="$BATS_TEST_TMPDIR/deployment"
    mkdir "$deploy" "$BATS_TEST_TMPDIR/tree"
    # Keep the parent writable by Bats even after the service creates its statistics.
    mkdir -m 700 "$deploy/data"
    cp "$BATS_TEST_DIRNAME/../../docker-compose.image.example.yaml" "$deploy/docker-compose.yaml"
    printf 'BACKUP_IMAGE=%s\nBACKUP_HOST_ROOT=%s/tree\n' "$image" "$BATS_TEST_TMPDIR" > "$deploy/.env"
    unset BACKUP_IMAGE BACKUP_HOST_ROOT BACKUP_CONFIG_DIR
    user="$(id -u):$(id -g)"
    direct=(docker run --rm -i --network none --user "$user" -e TERM=xterm-256color
        -v "$deploy:/config" --entrypoint /usr/local/bin/backup-config "$image" --config /config/config.yaml)
    create=$'6\na\ndocs\n9\n29\n01:05\n/not-mounted\n\n/out\ny\n0\n9\ny\n0'
    update=$'1\n1\nchanged\n0\n9\ny\n0'
}

compose_editor() {
    docker compose -p "$project" -f "$deploy/docker-compose.yaml" "$@"
}

teardown() {
    # Only this test's newly allocated project and disposable state volume.
    compose_editor --profile tools down --volumes >/dev/null 2>&1 || :
}

@test "direct Docker runs isolated as numeric user, persists changes and cleans up" {
    run "${direct[@]}" <<< "$create"
    [ "$status" -eq 0 ]
    [[ $output == *'Docker /'*'Configuration saved'* && $output != *'does not currently exist'* ]]
    [ "$(stat -c '%u:%g:%a' "$deploy/config.yaml")" = "$user:600" ]
    cp "$deploy/config.yaml" "$deploy/old"
    run "${direct[@]}" <<< $'1\n1\ncancelled\n0\n0\n2'
    [ "$status" -eq 0 ]
    cmp "$deploy/old" "$deploy/config.yaml"
    run "${direct[@]}" <<< "$update"
    [ "$status" -eq 0 ]
    cmp "$deploy/old" "$deploy/config.yaml".bak.*
    grep changed "$deploy/config.yaml"
    run docker run --rm -i --network none --user 34567:34567 -v "$deploy:/config:ro" \
        --entrypoint /usr/local/bin/backup-config "$image" --config /config/other.yaml <<< "$create"
    [ "$status" -ne 0 ]
    [ ! -e "$deploy/other.yaml" ]
}

@test "image-only Compose deployment can create and edit before and during normal service" {
    [ "$(compose_editor config --services)" = backup ]
    run compose_editor run --rm -T configurator <<< "$create"
    [ "$status" -eq 0 ]
    [ "$(stat -c '%u:%g' "$deploy/config.yaml")" = "$user" ]
    [ -z "$(compose_editor --profile tools ps -aq)" ]
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/tree")" ]
    run compose_editor run --rm -T configurator <<< $'1\n1\nrootedit\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [ "$(stat -c '%u:%g:%a' "$deploy/config.yaml")" = "$user:600" ]
    [ "$(stat -c '%u:%g:%a' "$deploy/config.yaml".bak.*)" = "$user:600" ]
    cp "$deploy/config.yaml" "$deploy/old"
    compose_editor up -d
    before=$(compose_editor ps -q backup)
    [ -n "$before" ]
    [ -z "$(compose_editor --profile tools ps -aq configurator)" ]
    run compose_editor run --rm -T --user "$user" configurator <<< "$update"
    [ "$status" -eq 0 ]
    grep changed "$deploy/config.yaml"
    previous=$(grep -l rootedit "$deploy/config.yaml".bak.*)
    cmp "$deploy/old" "$previous"
    [ "$(compose_editor ps -q backup)" = "$before" ]
    compose_editor exec -T backup cmp /app/config.yaml /dev/stdin < "$deploy/old"
    [ -z "$(ls -A "$BATS_TEST_TMPDIR/tree")" ]
}

@test "Compose uses the same dedicated host directory for Save, Exit and the backup file bind" {
    settings="$BATS_TEST_TMPDIR/Linux settings"
    mkdir -m 700 "$settings"
    printf 'BACKUP_CONFIG_DIR=%s\n' "$settings" >> "$deploy/.env"
    run compose_editor --profile tools config --format json configurator
    [ "$status" -eq 0 ]
    jq -e --arg data "$deploy/data" '.services.configurator |
        .network_mode!="none" and .tty and .stdin_open and
        any(.volumes[]; .source==$data and .target=="/data" and (.read_only|not))' <<< "$output"
    run compose_editor config --format json backup
    [ "$status" -eq 0 ]
    jq -e --arg config "$settings/config.yaml" --arg data "$deploy/data" '.services.backup.volumes |
        any(.[]; .source==$config and .target=="/app/config.yaml") and
        any(.[]; .source==$data and .target=="/data")' <<< "$output"
    run compose_editor run --rm -T configurator <<< "$create"
    [ "$status" -eq 0 ]
    [[ $output == *'[SUCCESS] Configuration saved to /config/config.yaml'*'No unsaved changes'* ]]
    [[ $output != *'You have unsaved'* && $output != *'NOT saved'* ]]
    [ "$(stat -c '%u:%g:%a' "$settings/config.yaml")" = "$user:600" ]
    cp "$settings/config.yaml" "$deploy/original"
    run compose_editor run --rm -T configurator <<< "$update"
    [ "$status" -eq 0 ]
    cmp "$deploy/original" "$settings/config.yaml".bak.*
    grep changed "$settings/config.yaml"
    [ ! -e "$deploy/config.yaml" ]
    [ -z "$(compose_editor --profile tools ps -aq)" ]
}

@test "two independent configurator containers cannot overwrite the first save" {
    cp "$BATS_TEST_DIRNAME/../../examples/minimal/config.yaml" "$deploy/config.yaml"
    mkfifo "$BATS_TEST_TMPDIR/in"
    "${direct[@]}" < "$BATS_TEST_TMPDIR/in" > "$BATS_TEST_TMPDIR/out" 2>&1 &
    pid=$!
    exec 7>"$BATS_TEST_TMPDIR/in"
    for ((i=0;i<100;i++)); do
        if grep -q 'MAIN MENU' "$BATS_TEST_TMPDIR/out"; then break; fi
        sleep .1
    done
    grep -q 'MAIN MENU' "$BATS_TEST_TMPDIR/out"
    "${direct[@]}" <<< "$update"
    printf '1\n1\nconflicting\n0\n9\n0\n2\n' >&7
    exec 7>&-
    wait "$pid"
    grep 'changed externally' "$BATS_TEST_TMPDIR/out"
    grep changed "$deploy/config.yaml"
}

@test "interactive Docker TTY renders colors" {
    # docker -it requires an actual host terminal, supplied by script below.
    command -v script >/dev/null || skip 'util-linux script unavailable'
    export EDITOR_IMAGE="$image" EDITOR_DIR="$deploy"
    # shellcheck disable=SC2016
    run timeout 40 script -qec 'docker run --rm -it --network none -e TERM=xterm-256color -v "$EDITOR_DIR:/config" --entrypoint /usr/local/bin/backup-config "$EDITOR_IMAGE"' /dev/null <<< 0
    [ "$status" -eq 0 ]
    [[ $output == *$'\e[96m'* ]]
}


@test "standalone launcher resolves its location and delegates one isolated session" {
    cp "$BATS_TEST_DIRNAME/../../backupeverything-config.sh" "$deploy/launcher"
    ln -s "$deploy/launcher" "$BATS_TEST_TMPDIR/start"
    cd "$BATS_TEST_TMPDIR"
    # No native validator in the deployment. Exercise Docker using the local image from .env.
    run env PATH=/usr/bin:/bin bash ./start --no-color <<< "$create"
    [ "$status" -eq 0 ]
    [[ $output == *'Docker /'* && $output != *$'\e'* ]]
    [ -s "$deploy/config.yaml" ]
    [ ! -e "$BATS_TEST_TMPDIR/config.yaml" ]
}

@test "Compose forwards TTY colors and NO_COLOR to the one-off service" {
    command -v script >/dev/null || skip 'util-linux script unavailable'
    cd "$deploy"
    export COMPOSE_PROJECT_NAME=$project TERM=xterm-256color
    unset NO_COLOR
    run timeout 40 script -qec 'docker compose run --rm configurator' /dev/null <<< 0
    [ "$status" -eq 0 ]
    [[ $output == *$'\e[96m'*'BACKUPEVERYTHING'* ]]
    NO_COLOR=1 run timeout 40 script -qec 'docker compose run --rm configurator' /dev/null <<< 0
    [ "$status" -eq 0 ]
    [[ $output != *$'\e[96m'* && $output == *BACKUPEVERYTHING* ]]
}

