#!/usr/bin/env bats

load '../fixtures/common.bash'

setup() {
    setup_fixture
    export ARCHIVES=$TEST_ROOT/out/local-archives COPIES=$TEST_ROOT/out/copy-archives
}
teardown() { teardown_fixture; }

@test "incremental mirror preserves full paths, files with spaces and symlinks" {
    ln -s note.txt "$TEST_ROOT/src/documents/link"
    export FILE_SOURCE="$TEST_ROOT/src/file with spaces"
    yq -i '.jobs[0].sources += [strenv(FILE_SOURCE)]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    mirror="$TEST_ROOT/out/mirror$TEST_ROOT/src"
    cmp "$TEST_ROOT/src/documents/note.txt" "$mirror/documents/note.txt"
    [ "$(readlink "$mirror/documents/link")" = note.txt ]
    cmp "$TEST_ROOT/src/file with spaces" "$mirror/file with spaces"
    before=$(stat -c '%i %Y' "$mirror/documents/note.txt")
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [ "$before" = "$(stat -c '%i %Y' "$mirror/documents/note.txt")" ]
    [ "$(read_state '.status')" = success ]
}

@test "dry run prints scoped deletions without changing destinations, logs or state" {
    yq -i '.logging.level = "error" | .jobs[0].preserve_path = false | .jobs[0].sync.delete = true |
        .jobs[0].pre_commands = ["echo dry-run-secret >&2; exit 99"]' "$BACKUP_CONFIG"
    mkdir -p "$TEST_ROOT/out/mirror/documents"
    touch "$TEST_ROOT/out/mirror/documents/expired" "$TEST_ROOT/out/mirror/unrelated"
    run "${BACKUP[@]}" --job documents --dry-run
    [ "$status" -eq 0 ]
    [[ $output == *'<redacted>'*'*deleting'*'expired'* ]]
    [[ $output == *'Rsync preview:'* ]]
    [[ $output != *dry-run-secret* ]]
    [ -e "$TEST_ROOT/out/mirror/documents/expired" ]
    [ -e "$TEST_ROOT/out/mirror/unrelated" ]
    [ ! -e "$TEST_ROOT/out/mirror/documents/note.txt" ]
    [ ! -e "$BACKUP_STATE_DIR" ]
    [ ! -e "$TEST_ROOT/logs" ]
}

@test "real delete remains scoped and missing sources prevent deletion" {
    yq -i '.jobs[0].preserve_path = false | .jobs[0].sync.delete = true |
        .jobs[0].exclude = ["*.bak"]' "$BACKUP_CONFIG"
    touch "$TEST_ROOT/src/documents/excluded.bak"
    mkdir -p "$TEST_ROOT/out/mirror/documents"
    touch "$TEST_ROOT/out/mirror/documents/expired" "$TEST_ROOT/out/mirror/keep"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [ ! -e "$TEST_ROOT/out/mirror/documents/expired" ]
    [ ! -e "$TEST_ROOT/out/mirror/documents/excluded.bak" ]
    [ -e "$TEST_ROOT/out/mirror/keep" ]
    last=$(read_state '.last_success_at')
    mv "$TEST_ROOT/src/documents" "$TEST_ROOT/src/missing"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *SOURCE_NOT_FOUND* ]]
    [ -e "$TEST_ROOT/out/mirror/documents/note.txt" ]
    [ "$last" = "$(read_state '.last_success_at')" ]
}

@test "an existing destination accepts new subdirectories without force" {
    yq -i 'del(.jobs[0].force)' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *DESTINATION_NOT_FOUND* ]]
    [ ! -e "$TEST_ROOT/out/mirror" ]
    mkdir "$TEST_ROOT/out/mirror"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    cmp "$TEST_ROOT/src/documents/note.txt" "$TEST_ROOT/out/mirror$TEST_ROOT/src/documents/note.txt"
}

@test "force creates no directories during a dry run or with a missing source" {
    run "${BACKUP[@]}" --job documents --dry-run
    [ "$status" -eq 0 ]
    [ ! -e "$TEST_ROOT/out/mirror" ]
    mv "$TEST_ROOT/src/documents" "$TEST_ROOT/src/absent"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *SOURCE_NOT_FOUND* ]]
    [ ! -e "$TEST_ROOT/src/documents" ]
    [ ! -e "$TEST_ROOT/out/mirror" ]
}

@test "an explicit log directory must already exist" {
    export LOG_PATH="$TEST_ROOT/explicit-logs"
    yq -i '.logging.directory = strenv(LOG_PATH)' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *'configured log directory does not exist'* ]]
    [ ! -e "$LOG_PATH" ]
}

@test "write paths with symlink components are rejected" {
    yq -i '.jobs[0].preserve_path = false' "$BACKUP_CONFIG"
    mkdir "$TEST_ROOT/out/mirror" "$TEST_ROOT/protected"
    ln -s "$TEST_ROOT/protected" "$TEST_ROOT/out/mirror/documents"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *'symbolic link in mirror target'* ]]
    [ ! -e "$TEST_ROOT/protected/note.txt" ]
}

@test "missing filesystem exposure does not fall back to the writable container layer" {
    export HOST_ROOT=$TEST_ROOT/host
    mkdir -p "$HOST_ROOT"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *DESTINATION_NOT_MOUNTED* ]]
    [ -z "$(find "$HOST_ROOT" -mindepth 1 -print -quit)" ]
}

@test "insufficient space and sentinel identity fail closed" {
    yq -i '.jobs[0].sync.min_free_space_mb = 1000000000' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *INSUFFICIENT_SPACE* ]]
    marker=$TEST_ROOT/out/.fixture-marker
    export marker
    yq -i '.jobs[0].sync.min_free_space_mb = 0 |
        .jobs[0].sentinel = {"path":strenv(marker),"value":"drive-id"}' "$BACKUP_CONFIG"
    printf 'wrong-id\n' > "$marker"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *MOUNT_NOT_AVAILABLE* ]]
    [ ! -e "$TEST_ROOT/out/mirror" ]
    printf 'drive-id\n' > "$marker"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
}

@test "hooks run in order and a failed export preserves the previous dump" {
    export TEST_ROOT
    cat >> "$BACKUP_CONFIG" <<'YAML'
    pre_commands:
      - 'printf first > "$TEST_ROOT/order"'
      - |
        printf second >> "$TEST_ROOT/order"
        printf export > "$TEST_ROOT/src/documents/dump.sql.tmp"
        mv "$TEST_ROOT/src/documents/dump.sql.tmp" "$TEST_ROOT/src/documents/dump.sql"
    post_commands:
      - 'printf third >> "$TEST_ROOT/order"'
YAML
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    [ "$(cat "$TEST_ROOT/order")" = firstsecondthird ]
    # shellcheck disable=SC2016
    yq -i '.jobs[0].pre_commands = [
        "printf broken > \"$TEST_ROOT/src/documents/dump.sql.tmp\"; false && mv \"$TEST_ROOT/src/documents/dump.sql.tmp\" \"$TEST_ROOT/src/documents/dump.sql\""]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [[ $output == *PRE_COMMAND_FAILED* ]]
    [ "$(cat "$TEST_ROOT/src/documents/dump.sql")" = export ]
}

@test "hook timeout and continued failures are reported accurately" {
    yq -i '.jobs[0].pre_commands = [{"command":"sleep 30","timeout_seconds":1,"continue_on_error":true}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 3 ]
    jq -e '.jobs.documents | .last_exit_code==3 and .last_status=="partial" and .failed_executions==1' \
        "$BACKUP_STATE_DIR/data/statistics.json"
    [ "$(read_state '.errors[0].code')" = COMMAND_TIMEOUT ]
    [ -f "$TEST_ROOT/out/mirror$TEST_ROOT/src/documents/note.txt" ]
    yq -i '.jobs[0].pre_commands = [] | .jobs[0].post_commands = ["exit 42"]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ "$(read_state '.errors[0].code')" = POST_COMMAND_FAILED ]
}

@test "--all continues after failure and rejects rsync partial results" {
    export OTHER_SOURCE="$TEST_ROOT/src/others" OTHER_DEST="$TEST_ROOT/out/other"
    yq -i '.jobs += [{"name":"other","schedule":"0 4 * * 0","sources":[strenv(OTHER_SOURCE)],
        "destination":strenv(OTHER_DEST),"force":true}]' "$BACKUP_CONFIG"
    mkdir "$TEST_ROOT/bin"
    cat > "$TEST_ROOT/bin/rsync" <<'SH'
#!/usr/bin/env bash
for arg in "$@"; do [[ $arg == */src/documents/ ]] && exit 24; done
exec /usr/bin/rsync "$@"
SH
    chmod +x "$TEST_ROOT/bin/rsync"
    PATH="$TEST_ROOT/bin:$PATH" run "${BACKUP[@]}" --all
    [ "$status" -eq 1 ]
    [[ $output == *'vanished during rsync'* ]]
    [ "$(read_state '.status' other)" = success ]
    [ "$(read_state '.status')" = failed ]
}

@test "archives contain only job members, restore correctly and prune completed copies independently" {
    yq -i '.jobs[0].preserve_path = false |
        .jobs[0].archive = {"enabled":true,"directory":strenv(ARCHIVES),"retention_count":2} |
        .jobs[0].copies = [{"name":"local","destination":strenv(COPIES),"retention_count":1}]' "$BACKUP_CONFIG"
    mkdir -p "$ARCHIVES" "$COPIES" "$TEST_ROOT/out/mirror"
    touch "$ARCHIVES/unrelated.tar.gz" "$TEST_ROOT/out/mirror/unrelated"
    for version in 1 2 3; do
        printf '%s\n' "$version" > "$TEST_ROOT/src/documents/note.txt"
        # Rsync compares size and mtime by default.
        touch -d "2026-01-0$version UTC" "$TEST_ROOT/src/documents/note.txt"
        run "${BACKUP[@]}" --job documents
        [ "$status" -eq 0 ]
    done
    local primary=("$ARCHIVES"/documents_*.tar.gz) copies=("$COPIES"/documents_*.tar.gz)
    [ "${#primary[@]}" -eq 2 ]
    [ "${#copies[@]}" -eq 1 ]
    [ -f "$ARCHIVES/unrelated.tar.gz" ]
    gzip -t -- "${copies[0]}"
    run tar -tzf "${copies[0]}"
    [ "$status" -eq 0 ]
    [[ $output != *unrelated* ]]
    mkdir "$TEST_ROOT/restore"
    tar -xf "${copies[0]}" -C "$TEST_ROOT/restore" -- documents/note.txt
    [ "$(cat "$TEST_ROOT/restore/documents/note.txt")" = 3 ]
    mkdir "$TEST_ROOT/restore/entire"
    tar -xf "${copies[0]}" -C "$TEST_ROOT/restore/entire"
    cmp "$TEST_ROOT/restore/documents/note.txt" "$TEST_ROOT/restore/entire/documents/note.txt"
    cmp "${copies[0]}" "$ARCHIVES/${copies[0]##*/}"
}

@test "SQLite export can be restored from a verified archive" {
    export TEST_ROOT
    sqlite3 "$TEST_ROOT/application.db" "CREATE TABLE notes (text); INSERT INTO notes VALUES ('backup fixture');"
    yq -i '.jobs[0].preserve_path = false |
        .jobs[0].archive = {"enabled":true,"directory":strenv(ARCHIVES),"force":true} |
        .jobs[0].sources = [strenv(TEST_ROOT) + "/src/documents/backup.sql"]' "$BACKUP_CONFIG"
    cat >> "$BACKUP_CONFIG" <<'YAML'
    pre_commands:
      - |
        set -eu
        tmp=$(mktemp "$TEST_ROOT/src/documents/.export.XXXXXX")
        trap 'rm -f -- "$tmp"' EXIT
        sqlite3 -batch -bail "$TEST_ROOT/application.db" .dump > "$tmp"
        mv -- "$tmp" "$TEST_ROOT/src/documents/backup.sql"
YAML
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    local archives=("$ARCHIVES"/*.tar.gz)
    mkdir "$TEST_ROOT/restore"
    tar -xf "${archives[0]}" -C "$TEST_ROOT/restore" -- backup.sql
    sqlite3 -batch -bail "$TEST_ROOT/restore/application.db" < "$TEST_ROOT/restore/backup.sql"
    [ "$(sqlite3 "$TEST_ROOT/restore/application.db" 'PRAGMA integrity_check;')" = ok ]
    [ "$(sqlite3 "$TEST_ROOT/restore/application.db" 'SELECT text FROM notes;')" = 'backup fixture' ]
}

@test "archive failure removes partial files and keeps the previous archive" {
    yq -i '.jobs[0].archive = {"enabled":true,"directory":strenv(ARCHIVES),"retention_count":1,"force":true}' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    local original=("$ARCHIVES"/*.tar.gz)
    mkdir "$TEST_ROOT/bin"
    printf '#!/bin/sh\nexit 9\n' > "$TEST_ROOT/bin/tar"
    chmod +x "$TEST_ROOT/bin/tar"
    PATH="$TEST_ROOT/bin:$PATH" run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ -e "${original[0]}" ]
    [ -z "$(find "$ARCHIVES" -name '*.partial' -print -quit)" ]
    [ "$(read_state '.errors[0].code')" = ARCHIVE_FAILED ]
}

@test "an archive that fails verification remains unpublished" {
    yq -i '.jobs[0].archive = {"enabled":true,"directory":strenv(ARCHIVES),"force":true}' "$BACKUP_CONFIG"
    mkdir "$TEST_ROOT/bin"
    # Tar invokes gzip for compression. Use a shim that fails only the explicit integrity check.
    cat > "$TEST_ROOT/bin/gzip" <<'SH'
#!/bin/sh
if [ "${1:-}" = -t ]; then exit 9; fi
exec /usr/bin/gzip "$@"
SH
    chmod +x "$TEST_ROOT/bin/gzip"
    PATH="$TEST_ROOT/bin:$PATH" run "${BACKUP[@]}" --job documents
    [ "$status" -eq 1 ]
    [ -z "$(find "$ARCHIVES" -type f -print -quit)" ]
    [ "$(read_state '.errors[0].code')" = ARCHIVE_VERIFICATION_FAILED ]
}

@test "log retention ignores unrelated files and actively locked logs" {
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 0 ]
    local logs=("$BACKUP_STATE_DIR"/logs/*.log)
    touch -d '30 days ago' "${logs[0]}" "$BACKUP_STATE_DIR/logs/other-project.log"
    exec {active_log}<"${logs[0]}"
    flock -n "$active_log"
    run "${BACKUP[@]}" --cleanup-logs
    [ "$status" -eq 0 ]
    [ -f "${logs[0]}" ]
    exec {active_log}<&-
    run "${BACKUP[@]}" --cleanup-logs
    [ "$status" -eq 0 ]
    [ ! -e "${logs[0]}" ]
    [ -f "$BACKUP_STATE_DIR/logs/other-project.log" ]
}
