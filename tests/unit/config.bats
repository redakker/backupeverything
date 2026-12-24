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
    yq -i '.jobs[0].copies = [{"name":"local","destination":"/store"}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'copies require archive.enabled'* ]]
}

@test "SSH copies select compression independently of local archives and inherit the sync reserve" {
    yq -i '.defaults.copies = [{"name":"remote","destination":"backup@example.org:/store"},
        {"name":"files","destination":"backup@example.org:/files","compress":false}] |
        .jobs[0].sync.min_free_space_mb=321' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 0 ]
    yq -o=json '.' "$BACKUP_CONFIG" | jq -ces --arg tz UTC -f "$APP/lib/config.jq" |
        jq -e '.jobs[0] | .archive.enabled==false and .archive.directory==null and
            .copies[0].compress==true and .copies[1].compress==false and
            all(.copies[]; .min_free_space_mb==321)'
}

@test "SSH jobs with inherited archiving use no implicit archive path or storage sensor" {
    yq -i '.defaults.archive.enabled=true | .jobs[0].copies=[
        {"name":"offsite","destination":"backup@example.org:/store"},
        {"name":"usb","destination":"/disk"}]' "$BACKUP_CONFIG"
    local effective
    effective=$(yq -o=json '.' "$BACKUP_CONFIG" | jq -ces --arg tz UTC -f "$APP/lib/config.jq")
    jq -e 'all(.paths[]; .field!="archive.directory")' <<< "$effective"
    jq -e -L "$APP/lib" 'include "monitor"; [destinations | .id]==["documents-mirror","9-documents-usb-copy"]' <<< "$effective"
    yq -i '.jobs[0].archive.directory="/archives"' "$BACKUP_CONFIG"
    yq -o=json '.' "$BACKUP_CONFIG" | jq -ces --arg tz UTC -f "$APP/lib/config.jq" |
        jq -e -L "$APP/lib" 'include "monitor"; any(destinations; .id=="documents-archive" and .path=="/archives")'
    yq -i 'del(.jobs[0].copies) | del(.jobs[0].archive)' "$BACKUP_CONFIG"
    yq -o=json '.' "$BACKUP_CONFIG" | jq -ces --arg tz UTC -f "$APP/lib/config.jq" |
        jq -e '.jobs[0] | .archive.directory==(.destination+".archives/documents")'
}

@test "compress is an SSH boolean and SSH roots never accept force" {
    yq -i '.jobs[0].archive.enabled=true | .jobs[0].copies = [
        {"name":"remote","destination":"backup@example.org:/store","compress":"false"}]' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'compress: expected a boolean'* ]]
    yq -i '.jobs[0].copies[0].compress=false | .jobs[0].copies[0].force=true' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'force: destination creation applies only to local copies'* ]]
    yq -i '.jobs[0].copies[0].destination="/store"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'compress'* ]]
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

@test "named SSH copies resolve in the snapshot, allow reuse and stay out of local storage checks" {
    cat >> "$BACKUP_CONFIG" <<'YAML'
    copies: [{name: nightly, connection: vault, destination: /store/docs/}]
  - name: photos
    schedule: "0 1 * * *"
    sources: [/photos]
    destination: /mirror
    copies: [{name: plain, connection: vault, destination: /store/photos, compress: false}]
ssh_connections:
  vault: {host: example.org, username: backup}
YAML
    "${BACKUP[@]}" --validate
    yq -o=json '.' "$BACKUP_CONFIG" | jq -ces --arg tz UTC -f "$APP/lib/config.jq" |
        jq -e -L "$APP/lib" 'include "monitor"; .ssh_connections.vault.port==22 and
        .jobs[0].copies[0].destination=="backup@example.org:/store/docs" and
        .jobs[0].copies[0].compress and .jobs[1].copies[0].compress==false and
        [destinations | .id]==["documents-mirror","photos-mirror"]'
    [ ! -e "$BACKUP_STATE_DIR" ]
    yq -i '.jobs[1].copies[0].destination="/store"' "$BACKUP_CONFIG"
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *overlaps* ]]
}

@test "duplicate SSH connection names in YAML fail before conversion" {
    cat >> "$BACKUP_CONFIG" <<'YAML'
ssh_connections:
  vault: {host: example.org, username: backup}
  vault: {host: other.example, username: other}
YAML
    run "${BACKUP[@]}" --validate
    [ "$status" -eq 2 ]
    [[ $output == *'duplicate YAML key: vault'* ]]
}

@test "unsafe or ambiguous SSH definitions and unresolved references are rejected even in defaults" {
    local config edit
    config='{"ssh_connections":{"vault":{"host":"server","username":"backup"}},
      "defaults":{"copies":[{"name":"offsite","connection":"vault","destination":"/store"}]},
      "jobs":[{"name":"docs","schedule":"0 * * * *","destination":"/mirror","sources":["/src"],"copies":[]}]}'
    jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$config"
    for edit in '.ssh_connections={"../foo":.ssh_connections.vault}' \
        '.ssh_connections["bad;name"] = .ssh_connections.vault' \
        '.ssh_connections.vault.port=0' '.ssh_connections.vault.port=65536' \
        '.ssh_connections.vault.username="-oProxyCommand"' '.ssh_connections.vault.host="other,server"' \
        '.ssh_connections.vault.host=":::bad:::"' '.ssh_connections.vault.host="bad..name"' \
        '.ssh_connections.vault.host="10.0.0.256"' \
        '.ssh_connections.vault.password="secret"' 'del(.ssh_connections)' \
        '.defaults.copies[0].connection="absent"' '.defaults.copies[0].force=true' \
        '.defaults.copies[0].destination="backup@server:/store"' '.defaults.copies[0].destination="/store;id"'; do
        run jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$(jq "$edit" <<< "$config")"
        [ "$status" -ne 0 ]
        [[ $output == *ssh_connections* || $output == *copies* ]]
    done
}

@test "SSH connections accept IPv6 and distinguish disjoint ports on the same host" {
    local config='{"ssh_connections":{"first":{"host":"::1","username":"backup"},
        "second":{"host":"::1","username":"backup","port":2222}},
        "jobs":[{"name":"docs","schedule":"0 * * * *","destination":"/mirror","sources":["/src"],
        "copies":[{"name":"first","connection":"first","destination":"/store"},
                  {"name":"second","connection":"second","destination":"/store"}]}]}'
    jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$config" |
        jq -e 'all(.jobs[0].copies[]; .destination=="backup@[::1]:/store")'
    run jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$(jq '.ssh_connections.second.port=22' <<< "$config")"
    [ "$status" -ne 0 ]
    [[ $output == *overlaps* ]]
}

@test "MQTT file settings cannot read a managed public key or trusted host file" {
    for file in id_ed25519 id_ed25519.pub known_hosts; do
        export SECRET_FILE="$BACKUP_STATE_DIR/data/ssh/vault/$file"
        yq -i '.mqtt.username_file=strenv(SECRET_FILE)' "$BACKUP_CONFIG"
        run "${BACKUP[@]}" --validate
        [ "$status" -eq 2 ]
        [[ $output == *'overlaps protected application path'* ]]
    done
}

@test "mixed directions share SSH connections and separate remote paths from local storage" {
    local config='{"ssh_connections":{"a":{"host":"::1","username":"reader","port":2222},"b":{"host":"nas","username":"backup"}},
      "jobs":[
        {"name":"local","schedule":"0 1 * * *","destination":"/local","sources":["/src"]},
        {"name":"push","schedule":"0 2 * * *","destination":"/push","sources":["/src"],
         "copies":[{"name":"send","connection":"b","destination":"/inbox"}],"post_commands":[{"run_on":"destination","command":"true"}]},
        {"name":"one","schedule":"0 3 * * *","destination":"/one","sources":["/local/a b/"],"source_connection":"a"},
        {"name":"two","schedule":"0 4 * * *","destination":"/two","sources":["/src"],"source_connection":"a"},
        {"name":"three","schedule":"0 5 * * *","destination":"/three","sources":["/src"],"source_connection":"b"}
      ]}'
    jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$config" |
        jq -e '([.jobs[].direction]==["local","push","pull","pull","pull"]) and
           .jobs[2].sources[0].target=="local/a b" and .jobs[2].connect_timeout_seconds==10 and
           .jobs[2].transfer_timeout_seconds==3600 and
           all(.paths[]; .job!="one" or .write or .path=="reader@[::1]:/local/a b")'
    run jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$(jq '.jobs[4].sources=["/inbox/db"]' <<< "$config")"
    [ "$status" -ne 0 ]
    [[ $output == *overlaps* ]]
}

@test "pull rejects unknown or contradictory endpoints, globs, invalid timeouts and hook locations" {
    local config='{"ssh_connections":{"box":{"host":"box","username":"reader"}},
        "jobs":[{"name":"docs","schedule":"0 * * * *","destination":"/mirror","sources":["/src"],"source_connection":"box"}]}'
    local rule
    for rule in '.source_connection="missing"' '.source_connection=null' '.direction="other"'         '.sources=["user@host:/path"]' '.sources=["/"]' '.sources=["/a/../b"]' '.sources=["/data*"]'         '.sources=[{"path":"/usb","required_mount":"/usb"}]' '.destination="user@host:/mirror"'         '.copies=[{"name":"remote","connection":"box","destination":"/store"}]'         '.copies=[{"name":"remote","destination":"backup@elsewhere:/store"}]'         '.pre_commands=[{"command":"true","run_on":"server"}]' '.post_commands=[{"command":"true","run_on":false}]'         '.connect_timeout_seconds=0' '.transfer_timeout_seconds=86401' 'del(.source_connection)|.connect_timeout_seconds=5'; do
        run jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$(jq ".jobs[0] |= ($rule)" <<< "$config")"
        [ "$status" -ne 0 ]
        [[ $output == *'jobs[docs]'* ]]
    done
    run jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$(jq '.defaults.copies=[{name:"copy",destination:"u@h:/store"}]' <<< "$config")"
    [ "$status" -ne 0 ]
    [[ $output == *remote* ]]
}

@test "a different SSH username cannot hide a push path that would prune a pull source" {
    local config='{"ssh_connections":{"box":{"host":"box","username":"reader"}},
        "jobs":[{"name":"docs","schedule":"0 * * * *","destination":"/mirror","sources":["/store/docs"],"source_connection":"box"},
          {"name":"offsite","schedule":"0 1 * * *","destination":"/local","sources":["/src"],
           "copies":[{"name":"copy","destination":"writer@box:/store"}]}]}'
    run jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$config"
    [ "$status" -ne 0 ]
    [[ $output == *overlaps* ]]
}

@test "explicit push destination commands reject ambiguous remote hosts after merging defaults" {
    local config='{"defaults":{"post_commands":[{"run_on":"destination","command":"true"}]},
        "jobs":[{"name":"docs","schedule":"0 * * * *","destination":"/mirror","sources":["/src"],
         "copies":[{"name":"one","destination":"backup@one:/docs"},{"name":"two","destination":"backup@two:/docs"}]}]}'
    run jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< "$config"
    [ "$status" -ne 0 ]
    [[ $output == *'destination commands'* ]]
}
