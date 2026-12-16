#!/usr/bin/env bats

load '../fixtures/common.bash'

setup() { setup_fixture; }
teardown() { teardown_fixture; }

@test "minimal config is valid and reports the job" {
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 0 ]
    run "${BACKUP[@]}" --list-jobs
    [ "$status" -eq 0 ]
    [[ $output == *'enabled=true'*'status=never_run'* ]]
}

@test "project branding keeps unnamed MQTT subscriptions and explicit names intact" {
    local config
    config=$(yq -N -o=json -I=0 '.' "$BACKUP_CONFIG")
    jq 'del(.name)' <<< "$config" | jq -ces --arg tz '' -f "$APP/lib/config.jq" |
        jq -e '.name=="backup-everything" and .mqtt.topic=="/backup/docker-backup"'
    jq -ces --arg tz '' -f "$APP/lib/config.jq" <<< "$config" |
        jq -e '.name=="fixture" and .mqtt.topic=="/backup/fixture"'
    jq 'del(.name) | .mqtt.topic="custom/topic"' <<< "$config" | jq -ces --arg tz '' -f "$APP/lib/config.jq" |
        jq -e '.name=="backup-everything" and .mqtt.topic=="custom/topic"'
}

@test "force requires a boolean and is unavailable for sources" {
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    yq -i '.jobs[0].force = "true"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'jobs[documents].force: expected a boolean'* ]]
    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    yq -i '.jobs[0].sources[0] = {"path":.jobs[0].sources[0],"force":true}' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'.sources[].force: unknown field'* ]]
}

@test "defaults deep-merge nested settings and replace lists" {
    yq -i '.defaults.sync.hardlinks = true | .defaults.exclude = ["*.bak"] |
        .jobs[0].sync.delete = true | .jobs[0].exclude = []' "$BACKUP_CONFIG"
    effective=$(yq -N -o=json -I=0 '.' "$BACKUP_CONFIG" | jq -ces --arg tz '' -f "$APP/lib/config.jq")
    jq -e '.jobs[0].sync | .hardlinks and .delete and .min_free_space_mb == 0 and (.acls|not)' <<< "$effective"
    jq -e '.jobs[0].exclude == [] and .jobs[0].preserve_path and .logging.retention_days == 10' <<< "$effective"
}

@test "unknown fields name the job and field" {
    yq -i '.jobs[0].sync.del = true' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'jobs[documents].sync.del: unknown field'* ]]
}

@test "invalid YAML, types and cron expressions are rejected" {
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    printf 'jobs: [\n' > "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    yq -i '.jobs[0].enabled = "false"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'expected a boolean'* ]]
    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    yq -i '.jobs[0].schedule = "BANANA * * * *"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'.schedule:'* ]]
    yq -i '.jobs[0].schedule = "0 1 L * *"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'.schedule:'* ]]
    yq -i '.jobs[0].schedule = "0 1 * JAN MON-FRI"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 0 ]
}

@test "duplicate YAML keys and multiple YAML documents are rejected" {
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    printf '\njobs: []\n' >> "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'duplicate YAML key: jobs'* ]]
    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    printf '\n---\nname: duplicate\n' >> "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'expected exactly one YAML document'* ]]
}

@test "hook commands accept newlines and reject embedded NUL" {
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    printf '    pre_commands:\n      - "%s"\n' 'printf ok\nprintf done' >> "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 0 ]

    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    printf '    pre_commands:\n      - "%s"\n' 'printf ok\0printf done' >> "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'expected nonempty shell text without NUL'* ]]
}

@test "duplicate names, unsafe paths and unsupported options are rejected" {
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    yq -i '.jobs += [.jobs[0]]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'duplicate value documents'* ]]
    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    yq -i '.jobs[0].destination += "/../unsafe"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'without . or .. segments'* ]]
    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    yq -i '.jobs[0].copies = [{"name":"remote","destination":"backup@example.org:/store"}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'copies require archive.enabled'* ]]
}

@test "overlapping destinations, source recursion and duplicate basenames are rejected" {
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    yq -i '.jobs[0].destination = .jobs[0].sources[0] + "mirror"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'overlaps'* ]]
    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    yq -i '.jobs[0].preserve_path = false | .jobs[0].sources += ["/elsewhere/documents"]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'duplicate value documents'* ]]
}

@test "CLI help version and argument validation" {
    run "${BACKUP[@]}" --help
    [ "$status" -eq 0 ]
    [[ $output == *'--dry-run'* ]]
    run "${BACKUP[@]}" --version
    [ "$status" -eq 0 ]
    [[ $output == 'backup-everything '* ]]
    run "${BACKUP[@]}" --validate --dry-run
    [ "$status" -eq 2 ]
    run "${BACKUP[@]}" --job
    [ "$status" -eq 2 ]
    run "${BACKUP[@]}" --job absent
    [ "$status" -eq 2 ]
    yq -i '.jobs[0].enabled = false' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --job documents
    [ "$status" -eq 4 ]
    [ ! -e "$BACKUP_STATE_DIR" ]
}
