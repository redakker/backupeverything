#!/usr/bin/env bats

load '../fixtures/common.bash'

setup() {
    setup_fixture
    editor=$TEST_ROOT/backupeverything-config.sh
    if [[ -f $BATS_TEST_DIRNAME/../../backupeverything-config.sh ]]; then
        editor="$BATS_TEST_DIRNAME/../../backupeverything-config.sh"
    else
        # Exercise the native launcher with the installed engine on PATH.
        cp /usr/local/bin/backup-config "$editor"
    fi
    edit=(bash "$editor" --config "$BACKUP_CONFIG")
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
}

teardown() { teardown_fixture; }

@test "MQTT form validates and saves the optional monitoring and Discovery settings" {
    run "${edit[@]}" <<< $'4\n1\ny\nbroker\n12\ny\n13\nhomelab\n14\n60\n15\ny\n16\nha\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.mqtt | .monitoring=={enabled:true,instance_id:"homelab",heartbeat_interval:60}
        and .homeassistant=={enabled:true,discovery_prefix:"ha"}'
}

unchanged() {
    cmp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    [ -z "$(compgen -G "$BACKUP_CONFIG.bak.*")" ]
    [ -z "$(compgen -G "$TEST_ROOT/.backup-config.*")" ]
}

@test "draft view inherits recursively without changing runtime validation of empty jobs" {
    local draft='{"defaults":{"sync":{"min_free_space_mb":0},"exclude":["a"]},"jobs":[{"sync":{"delete":true},"exclude":[]}]}'
    jq -ces --arg tz UTC --arg inspect draft -f "$APP/lib/config.jq" <<< "$draft" |
        jq -e '.defaults.exclude==["a"] and .jobs[0].exclude==[] and .jobs[0].sync.delete and
          .jobs[0].sync.min_free_space_mb==0 and .jobs[0].sync.acls==false'
    run jq -ces --arg tz UTC -f "$APP/lib/config.jq" <<< '{"jobs":[]}'
    [ "$status" -ne 0 ]
    [[ $output == *'at least one job'* ]]
}

@test "opening and saving unchanged avoids replacing even the inode" {
    inode=$(stat -c %i "$BACKUP_CONFIG")
    run "${edit[@]}" <<< $'7\n9\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'validation passed'*'unchanged'* ]]
    [ "$inode" = "$(stat -c %i "$BACKUP_CONFIG")" ]
    unchanged
}

@test "invalid input fails closed before offering to edit" {
    for invalid in 'jobs: [' 'jobs: []' 'bogus: true' 'logging: false' $'---\nname: duplicate' 'name: &alias example'; do
        cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
        printf '%s\n' "$invalid" >> "$BACKUP_CONFIG"
        cp "$BACKUP_CONFIG" "$TEST_ROOT/bad"
        run "${edit[@]}" <<< 9
        [ "$status" -eq 1 ]
        [[ $output == *'[ERROR]'* && $output != *'MAIN MENU'* ]]
        cmp "$BACKUP_CONFIG" "$TEST_ROOT/bad"
    done
}

@test "atomic edit preserves private permissions, comments and exact backup" {
    printf '# operator note\n' >> "$BACKUP_CONFIG"
    chmod 640 "$BACKUP_CONFIG"
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    before=$(stat -c %u:%g:%a "$BACKUP_CONFIG")
    run "${edit[@]}" <<< $'1\n1\n001\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'[SUCCESS] Configuration saved'*'--force-recreate backup'* ]]
    cmp "$TEST_ROOT/original" "$BACKUP_CONFIG".bak.*
    grep -F 'operator note' "$BACKUP_CONFIG"
    [ "$(stat -c %u:%g:%a "$BACKUP_CONFIG")" = "$before" ]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.name=="001" and .defaults.sync.min_free_space_mb==0'
    [ -z "$(compgen -G "$TEST_ROOT/.backup-config.*")" ]
}

@test "missing config remains absent until a valid wizard is explicitly saved" {
    local new_config="$TEST_ROOT/new config.yaml"
    run bash "$editor" --config "$new_config" <<< $'6\na\nfirst\n:c\n0\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'Project        backup-everything'* ]]
    [ ! -e "$new_config" ]
    run bash "$editor" --config "$new_config" <<< $'6\na\nfirst\n7\n03:05\n/src files\n\n/store\ny\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'Daily at 03:05'* ]]
    [[ $output == *'Draft validated'*'Save this configuration'*'[SUCCESS] Configuration saved to '*'No unsaved changes'* ]]
    [[ $output != *'You have unsaved configuration changes'* ]]
    [ "$(stat -c %a "$new_config")" = 600 ]
    yq -o=json "$new_config" | jq -e '. == {jobs:[{name:"first",schedule:"5 3 * * *",sources:["/src files"],destination:"/store"}]}'
    "${BACKUP[@]}" --config "$new_config" --validate
    [ ! -e "$BACKUP_STATE_DIR" ]
}

@test "a filesystem ignoring private modes cannot receive even a temporary draft" {
    # Simulate a Windows-backed WSL directory without Unix metadata.
    mkdir "$TEST_ROOT/bin"
    cat > "$TEST_ROOT/bin/mktemp" <<'SH'
#!/usr/bin/env bash
temp=$(/usr/bin/mktemp "$@") || exit 1
case $temp in */.backup-config.*) chmod 0777 "$temp" ;; esac
printf '%s\n' "$temp"
SH
    chmod +x "$TEST_ROOT/bin/mktemp"
    PATH="$TEST_ROOT/bin:$PATH" run "${edit[@]}" <<< $'1\n1\nchanged\n0\n9\n0\n2'
    [ "$status" -eq 0 ]
    [[ $output != *'Save this configuration'* && $output != *'Configuration saved'* ]]
    [[ $output == *'0. Exit'*'[ERROR] Configuration NOT saved.'*'0777'*'WSL'*'Select an option'*'You have unsaved'* ]]
    unchanged
}

@test "invalid overlapping draft cannot replace a valid original" {
    run "${edit[@]}" <<< "6
1
5
$TEST_ROOT/src/documents
0
0
7
9
0
2"
    [ "$status" -eq 0 ]
    [[ $output == *'overlaps'* ]]
    unchanged
}

@test "resetting a sync override and clearing lists keeps other values sparse" {
    yq -i '.defaults.exclude=["*.tmp"] | .defaults.sync.acls=true | .jobs[0].sync={"acls":false,"delete":false}' "$BACKUP_CONFIG"
    run "${edit[@]}" <<< $'6\n1\n9\n4\n:i\n0\n8\nx\n0\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs[0].sync=={delete:false} and .jobs[0].exclude==[] and .defaults.exclude==["*.tmp"]'
    [[ $output == *'job override'*'global default'* ]]
}

@test "symlinks and special files are never opened as configuration" {
    ln -s "$BACKUP_CONFIG" "$TEST_ROOT/link"
    mkfifo "$TEST_ROOT/pipe"
    for file in link pipe; do
        run timeout 5 bash "$editor" --config "$TEST_ROOT/$file" <<< 0
        [ "$status" -eq 1 ]
        [[ $output == *'[ERROR]'* ]]
    done
    unchanged
}

@test "cancellation, EOF and held lock leave no candidates" {
    run "${edit[@]}" <<< $'1\n1\nchanged\n0\n9\nn\n0\n2'
    [ "$status" -eq 0 ]
    unchanged
    run "${edit[@]}" <<< $'1\n1\nchanged\n0\n9'
    [ "$status" -eq 1 ]
    unchanged
    exec 8<"$TEST_ROOT"
    flock -n 8
    run "${edit[@]}" <<< $'1\n1\nchanged\n0\n9\ny\n0\n2'
    [[ $output == *'[ERROR]'*'lock'* ]]
    [[ $output == *'Draft validated'*'0. Exit'*'[ERROR] Configuration NOT saved.'*'Select an option'* ]]
    [[ $output != *'[SUCCESS] Configuration validation passed.'* ]]
    unchanged
}

@test "failed backup or failed atomic rename preserves original" {
    mkdir "$TEST_ROOT/bin"
    for tool in ln mv; do
        ln -s /bin/false "$TEST_ROOT/bin/$tool"
        PATH="$TEST_ROOT/bin:$PATH" run "${edit[@]}" <<< $'1\n1\nchanged\n0\n9\ny\n0\n2'
        [[ $output == *'[ERROR]'* && $output != *'Configuration saved'* ]]
        cmp "$TEST_ROOT/original" "$BACKUP_CONFIG"
        [ -z "$(compgen -G "$TEST_ROOT/.backup-config.*")" ]
        unlink "$TEST_ROOT/bin/$tool"
    done
}

@test "advanced editors keep shell text literal, hide it in summaries and never run hooks" {
    # Literal Bash input must survive without expansion.
    # shellcheck disable=SC2016
    text='  printf "%s\n" "$HOME" | cat > "some file"  '
    run "${edit[@]}" <<INPUT
6
1
12
a
:m
$text
touch $TEST_ROOT/ran

:end
2
900
3
y
0
0
13
a
echo hiddenMarker
0
0
8
a
*.tmp
a
.git/
m
2
1
r
2
0
10
1
y
5
0
0
11
a
1
disk
/disk/backups
5
y
0
a
2
ssh
backup@vault:/store
5
22
0
0
14
1
$TEST_ROOT
2
$TEST_ROOT/.id
guard
0
0
0
8
2
0
9
y
0
INPUT
    [ "$status" -eq 0 ]
    [[ $output != *hiddenMarker* && $output != *'printf "%s'* ]]
    [ ! -e "$TEST_ROOT/ran" ] && [ ! -e "$TEST_ROOT/out/mirror" ]
    yq -o=json "$BACKUP_CONFIG" | jq -e --arg command "$text"$'\n'"touch $TEST_ROOT/ran"$'\n' '
      .jobs[0] | .pre_commands==[{command:$command,timeout_seconds:900,continue_on_error:true}] and
      .post_commands==["echo hiddenMarker"] and .exclude==[".git/"] and .archive.retention_count==0 and
      .copies[0].force and .copies[1].connect_timeout_seconds==22 and .sentinel.value=="guard"'
}

@test "the editor saves an uncompressed SSH copy without asking for local archiving" {
    run "${edit[@]}" <<< $'6\n1\n11\na\n2\nfiles\nbackup@vault:/store\n7\nn\n0\n0\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs[0] | .archive==null and
      .copies==[{"name":"files","destination":"backup@vault:/store","compress":false}]'
}

@test "MQTT credentials are references and TLS automatic port is never materialized" {
    run "${edit[@]}" <<< $'4\n1\ny\nmqtt.example.net\n3\n1884\n3\n:u\n9\ny\n11\n2\nTEST_USER\nTEST_PASSWORD\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *8883* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.mqtt|.enabled and .tls.enabled and (has("port")|not) and .password_env=="TEST_PASSWORD"'
}

@test "job clone starts disabled, can be moved, renamed, enabled and removed" {
    run "${edit[@]}" <<< $'6\nc\n1\nsecond\n/out2\ny\nm\n2\n1\n1\n1\nrenamed\n2\ny\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *DISABLED* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs[0].name=="renamed" and .jobs[0].enabled and .jobs[1].name=="documents"'
    run "${edit[@]}" <<< $'6\n1\nd\ny\n1\n2\nn\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs|length==1 and .[0].enabled==false'
}

@test "sources support spaces, mapping protection, reorder, edit and removal" {
    run "${edit[@]}" <<< $'6\n1\n4\na\n/some file\nm\n2\n1\n1\n1\n/mnt/disk/file name\n2\n1\n/mnt/disk\n2\n/mnt/disk/.id\ndisk1\n0\n0\nr\n2\n0\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs[0].sources==[{path:"/mnt/disk/file name",required_mount:"/mnt/disk",sentinel:{path:"/mnt/disk/.id",value:"disk1"}}]'
}


@test "viewing inherited data does not turn it into overrides" {
    yq -i '.defaults.exclude=["*.swp"] | .defaults.pre_commands=["echo hello"]' "$BACKUP_CONFIG"
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    run "${edit[@]}" <<< $'6\n1\n8\n1\n\n0\n12\n1\n0\n0\n0\n0\n9\n0'
    [ "$status" -eq 0 ]
    unchanged
}

@test "explicit resets preserve adjacent operator comments and empty maps" {
    printf 'logging: {level: debug}\n# operator note\nscheduler: {}\n' >> "$BACKUP_CONFIG"
    run "${edit[@]}" <<< $'2\n1\n:i\n0\n3\n3\n:u\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    grep -F 'operator note' "$BACKUP_CONFIG"
    yq -o=json "$BACKUP_CONFIG" | jq -e '.scheduler=={} and (.logging.level==null)'
}

@test "invalid wizard input retries safely, back keeps fields and cancel restores nested settings" {
    run "${edit[@]}" <<< $'bad\n6\na\ndocuments\nanother\n10\n99 * * * *\n7\n09:30\n:b\n\n/src\n\nrelative\n/out\n:b\n\n\na\n9\n1\ny\nn\n2\n99\n:c\n0\ny\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'[ERROR]'*'already exists'*'Invalid cron'*'absolute path'*'mirror deletion'* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs[1] == {name:"another",schedule:"30 9 * * *",sources:["/src"],destination:"/out"}'
}

@test "new default changes affect inherited jobs only and validation becomes outdated" {
    yq -i '.jobs[0].sync.hardlinks=false' "$BACKUP_CONFIG"
    run "${edit[@]}" <<< $'7\n5\n9\n2\n2048\n3\ny\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *Outdated*'Changed defaults'*documents* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs[0].sync=={hardlinks:false} and .defaults.sync=={hardlinks:true,min_free_space_mb:2048}'
}

@test "collision does not replace a prior snapshot or follow a backup symlink" {
    mkdir "$TEST_ROOT/bin"
    printf '#!/bin/sh\necho 20261215-232000\n' > "$TEST_ROOT/bin/date"
    chmod +x "$TEST_ROOT/bin/date"
    ln -s "$TEST_ROOT/missing" "$BACKUP_CONFIG.bak.20261215-232000"
    PATH="$TEST_ROOT/bin:$PATH" run "${edit[@]}" <<< $'1\n1\nchanged\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [ ! -e "$TEST_ROOT/missing" ]
    cmp "$TEST_ROOT/original" "$BACKUP_CONFIG.bak.20261215-232000.1"
}

@test "TERM while awaiting confirmation cleans private work and leaves the original" {
    mkfifo "$TEST_ROOT/input"
    "${edit[@]}" < "$TEST_ROOT/input" > "$TEST_ROOT/output" 2>&1 &
    pid=$!
    exec 7>"$TEST_ROOT/input"
    printf '1\n1\nnewname\n0\n9\n' >&7
    for ((i=0;i<200;i++)); do
        if grep -Fq 'Save this configuration' "$TEST_ROOT/output"; then break; fi
        sleep .05
    done
    grep -Fq 'Save this configuration' "$TEST_ROOT/output"
    kill -TERM "$pid"
    code=0
    wait "$pid" || code=$?
    exec 7>&-
    [ "$code" -eq 143 ]
    unchanged
}

@test "interactive terminal uses orange or yellow, disabling color suppresses escapes" {
    command -v script >/dev/null || skip 'util-linux script unavailable'
    export TEST_EDITOR=$editor
    unset NO_COLOR
    for term in xterm-256color xterm dumb; do
        # The child PTY expands these two environment variables.
        # shellcheck disable=SC2016
        TERM=$term COLUMNS=32 run script -qec 'bash "$TEST_EDITOR" --config "$BACKUP_CONFIG"' /dev/null <<< $'2\n0\n0'
        [ "$status" -eq 0 ]
        case $term in
            xterm-256color) [[ $output == *$'\e[38;5;208m[WARNING]'* ]] ;;
            xterm) [[ $output == *$'\e[33m[WARNING]'* ]] ;;
            dumb) [[ $output != *$'\e'* ]] ;;
        esac
    done
    # shellcheck disable=SC2016
    TERM=xterm NO_COLOR=1 run script -qec 'bash "$TEST_EDITOR" --config "$BACKUP_CONFIG"' /dev/null <<< 0
    [[ $output != *$'\e'* ]]
    # shellcheck disable=SC2016
    TERM=xterm run script -qec 'bash "$TEST_EDITOR" --config "$BACKUP_CONFIG" --no-color' /dev/null <<< 0
    [[ $output != *$'\e'* ]]
    TERM=xterm run "${edit[@]}" <<< 0
    [[ $output != *$'\e'* ]]
}

@test "standalone discovery rejects incorrect yq, honors image precedence and never sources .env" {
    mkdir "$TEST_ROOT/bin"
    cp "$editor" "$TEST_ROOT/launcher"
    printf '#!/bin/sh\necho "yq 3.4"\n' > "$TEST_ROOT/bin/yq"
    ln -s /bin/false "$TEST_ROOT/bin/docker"
    chmod +x "$TEST_ROOT/bin/yq"
    # Literal .env command substitution must never run.
    # shellcheck disable=SC2016
    printf 'BACKUP_IMAGE="example:latest-legacy"\nUNUSED=$(touch %s/ran)\n' "$TEST_ROOT" > "$TEST_ROOT/.env"
    unset BACKUP_IMAGE
    cd /
    PATH="$TEST_ROOT/bin:$PATH" run bash "$TEST_ROOT/launcher" <<< n
    [ "$status" -eq 3 ]
    [[ $output == *example:latest-legacy* ]]
    [ ! -e "$TEST_ROOT/ran" ]
    PATH="$TEST_ROOT/bin:$PATH" BACKUP_IMAGE=other:latest run bash "$TEST_ROOT/launcher" <<< n
    [ "$status" -eq 3 ]
    [[ $output == *other:latest* ]]
    ln -s /usr/bin/realpath "$TEST_ROOT/bin/realpath"
    unlink "$TEST_ROOT/bin/docker"
    PATH="$TEST_ROOT/bin" run /bin/bash "$TEST_ROOT/launcher" <<< 0
    [ "$status" -eq 3 ]
    [[ $output == *'validator'* ]]
}


@test "editing an inherited copy does not pin the job's derived reserve" {
    yq -i '.defaults.archive.enabled=true | .defaults.copies=[{"name":"disk","destination":"/other"}]' "$BACKUP_CONFIG"
    run "${edit[@]}" <<< $'6\n1\n11\n1\n3\n7\n0\n0\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs[0].copies==[{name:"disk",destination:"/other",retention_count:7}]'
}

@test "unset and reset same setting leaves original bytes and key order intact" {
    run "${edit[@]}" <<< $'1\n1\n:u\n1\nfixture\n0\n9\n0'
    [ "$status" -eq 0 ]
    unchanged
}

@test "confirmation checks for external edits after validation" {
    mkfifo "$TEST_ROOT/input"
    "${edit[@]}" < "$TEST_ROOT/input" > "$TEST_ROOT/output" 2>&1 &
    pid=$!
    exec 7>"$TEST_ROOT/input"
    printf '1\n1\nnewname\n0\n9\n' >&7
    for ((i=0;i<200;i++)); do
        if grep -Fq 'Save this configuration' "$TEST_ROOT/output"; then break; fi
        sleep .05
    done
    grep -Fq 'Save this configuration' "$TEST_ROOT/output"
    printf '# external\n' >> "$BACKUP_CONFIG"
    cp "$BACKUP_CONFIG" "$TEST_ROOT/original"
    printf 'y\n0\n2\n' >&7
    exec 7>&-
    wait "$pid"
    grep 'changed externally' "$TEST_ROOT/output"
    unchanged
}


@test "semantic preview names new nested settings with units and hides commands" {
    run "${edit[@]}" <<< $'6\n1\n9\n2\n42\n0\n12\na\nsecret-content\n0\n0\n0\n0\n8\n2\n0\n0\n2'
    [ "$status" -eq 0 ]
    [[ $output == *'42 MiB'*'jobs.documents.sync.min_free_space_mb'* && $output != *secret-content* ]]
    unchanged
}

@test "leaving an existing MQTT broker disabled preserves credentials and connection metadata" {
    yq -i '.mqtt={"enabled":true,"host":"broker","username_env":"SECRET","password_file":"/secrets/pass","tls":{"enabled":true}}' "$BACKUP_CONFIG"
    SECRET=privateValue run "${edit[@]}" <<< $'4\n1\nn\n0\n8\n3\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output != *privateValue* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.mqtt=={enabled:false,host:"broker",username_env:"SECRET",password_file:"/secrets/pass",tls:{enabled:true}}'
}

@test "file discovery refuses symlink traversal even before a parent segment" {
    mkdir -p "$TEST_ROOT/nested/dir"
    ln -s "$TEST_ROOT/nested/dir" "$TEST_ROOT/alias"
    run bash "$editor" --config "$TEST_ROOT/alias/../config.yaml" <<< 0
    [ "$status" -eq 1 ]
    unchanged
}

@test "repeated saves update the baseline and discard only edits since last save" {
    run "${edit[@]}" <<< $'1\n1\nfirst\n0\n9\ny\n1\n1\nsecond\n0\n9\ny\n1\n1\nthird\n0\n0\n2'
    [ "$status" -eq 0 ]
    [ "$(yq '.name' "$BACKUP_CONFIG")" = second ]
    grep -q 'first' "$BACKUP_CONFIG".bak.*
    grep -q 'fixture' "$BACKUP_CONFIG".bak.*
}

@test "aliases, invalid timezones and duplicate nested YAML keys leave the file alone" {
    for invalid in '    exclude: &patterns ["*.tmp"]' '    sync: {acls: false, acls: true}'; do
        cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
        printf '%s\n' "$invalid" >> "$BACKUP_CONFIG"
        run "${edit[@]}" <<< 0
        [ "$status" -eq 1 ]
        [[ $output == *'[ERROR]'* ]]
    done
    cp "$TEST_ROOT/original" "$BACKUP_CONFIG"
    run "${edit[@]}" <<< $'1\n2\n3\nInvalid/Zone\n1\n0\n9\ny\n0'
    [[ $output == *'Unknown IANA timezone'* ]]
    [ "$(yq '.timezone' "$BACKUP_CONFIG")" = UTC ]
}

ssh_editor_fixture() {
    export TEST_ROOT
    export PATH=$TEST_ROOT/bin:$PATH
    mkdir "$TEST_ROOT/bin"
    ssh-keygen -q -t ed25519 -N '' -f "$TEST_ROOT/server"
    cat > "$TEST_ROOT/bin/ssh-keyscan" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$TEST_ROOT/scans"
if [ -n "$SCAN_ERROR" ]; then
    printf '%s\n' "$SCAN_ERROR" >&2
    exit 1
fi
printf '[vault]:2222 %s\n' "$(cat "$TEST_ROOT/server.pub")"
SH
    cat > "$TEST_ROOT/bin/ssh-copy-id" <<'SH'
#!/bin/sh
# The legacy installer only knows -i, -p and -o for this operation.
for arg do
    if [ "$arg" = -F ]; then echo 'ERROR: invalid option (-F)' >&2; exit 1; fi
done
printf '%s\n' "$*" >> "$TEST_ROOT/install"
exit "${INSTALL_RC:-0}"
SH
    cat > "$TEST_ROOT/bin/ssh" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$TEST_ROOT/checks"
if [ -n "$SSH_FAILURE" ]; then echo "$SSH_FAILURE" >&2; exit 255; fi
case "$*" in *'bash -s -- check /denied') exit 43 ;; esac
SH
    chmod +x "$TEST_ROOT"/bin/*
    keys=$BACKUP_STATE_DIR/data/ssh/offsite
    add=$'10\n2\noffsite\nvault\n2222\nbackupuser\n'
}

@test "SSH host key lookup explains connection errors without printing server text or changing trust" {
    ssh_editor_fixture
    local request=$'10\n2\noffsite\n192.0.2.1\n\nbackupuser\n'
    SCAN_ERROR='connect: Connection refused (untrusted diagnostic)' run "${edit[@]}" <<< "$request"$'0\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'192.0.2.1:22'*'Connection refused'* && $output != *'untrusted diagnostic'* ]]
    [ ! -e "$keys/known_hosts" ] && [ ! -e "$TEST_ROOT/install" ]
    cp "$keys/id_ed25519" "$TEST_ROOT/first"
    SCAN_ERROR='connect: Network is unreachable' run "${edit[@]}" <<< "$request"$'0\n0'
    [[ $output == *'Network is unreachable'* ]]
    SCAN_ERROR='connect: Connection timed out' run "${edit[@]}" <<< "$request"$'0\n0'
    [[ $output == *'timed out'* ]]
    [ ! -e "$keys/known_hosts" ] && [ ! -e "$TEST_ROOT/install" ]
    cmp "$TEST_ROOT/first" "$keys/id_ed25519"
    unchanged
}

@test "SSH setup requires explicit fingerprint approval and a second confirmation, then reuses the original key" {
    ssh_editor_fixture
    run "${edit[@]}" <<< "$add"$'\n0\n0'
    [ "$status" -eq 0 ]
    [[ $output == *SHA256:* && $output != *'Continue with SSH setup'* ]]
    [ ! -e "$keys/known_hosts" ]
    [ ! -e "$TEST_ROOT/install" ]
    unchanged
    cp "$keys/id_ed25519" "$TEST_ROOT/first"
    run "${edit[@]}" <<< "$add"$'y\nn\n0\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'does not read, store, or log'* ]]
    [ ! -e "$TEST_ROOT/install" ]
    unchanged
    ssh-keygen -F '[vault]:2222' -f "$keys/known_hosts"
    INSTALL_RC=1 run "${edit[@]}" <<< "$add"$'y\n0\n0'
    [[ $output == *administrator* ]]
    unchanged
    SSH_FAILURE='Permission denied (publickey).' run "${edit[@]}" <<< "$add"$'y\n0\n0'
    [[ $output == *'authentication failed'* ]]
    unchanged
    cmp "$TEST_ROOT/first" "$keys/id_ed25519"
    mv "$TEST_ROOT/server.pub" "$TEST_ROOT/old"
    cp "$keys/id_ed25519.pub" "$TEST_ROOT/server.pub"
    run "${edit[@]}" <<< "$add"$'0\n0'
    [[ $output == *'host key changed'* ]]
    unchanged
    cmp "$TEST_ROOT/first" "$keys/id_ed25519"
}

@test "SSH setup, list, test and copy selection use the same private credentials and nonstandard port" {
    ssh_editor_fixture
    run "${edit[@]}" <<< "$add"$'y\ny\n1\n3\n1\n0\n6\n1\n11\na\n2\nnightly\n1\n/store\n0\n0\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'Passwordless SSH authentication verified'*'USERNAME'*'Remote destination directory'* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.ssh_connections=={"offsite":{"host":"vault","port":2222,"username":"backupuser"}} and
        .jobs[0].copies==[{"name":"nightly","connection":"offsite","destination":"/store"}]'
    [ "$(stat -c %a "$keys")" = 700 ]
    [ "$(stat -c %a "$keys/..")" = 700 ]
    [ "$(stat -c %a "$keys/id_ed25519")" = 600 ]
    grep -F -- '-p 2222' "$TEST_ROOT/scans"
    grep -F 'id_ed25519.pub' "$TEST_ROOT/install"
    grep -F -- '-F /dev/null' "$TEST_ROOT/checks"
    for args in install checks; do
        grep -F -- '-p 2222' "$TEST_ROOT/$args"
        grep -F "$keys/known_hosts" "$TEST_ROOT/$args"
        grep -F 'StrictHostKeyChecking=yes' "$TEST_ROOT/$args"
        grep -F 'backupuser@vault' "$TEST_ROOT/$args"
    done
    [ "$(wc -l < "$TEST_ROOT/checks")" -eq 3 ]
    grep -F 'BatchMode=yes' "$TEST_ROOT/checks"
    grep -F 'IdentitiesOnly=yes' "$TEST_ROOT/checks"
    grep -F 'IdentityAgent=none' "$TEST_ROOT/checks"
    grep -F "$keys/id_ed25519" "$TEST_ROOT/checks"
    grep -F '/store' "$TEST_ROOT/checks"
    [[ $output != *'PRIVATE KEY'* && $output != *"$(cut -d' ' -f2 "$keys/id_ed25519.pub")"* ]]
    run "${edit[@]}" <<< $'10\n4\n1\n0\n0'
    [[ $output == *'in use'* ]]
    [ -s "$keys/id_ed25519" ]
    chmod 644 "$keys/id_ed25519"
    run "${edit[@]}" <<< $'10\n3\n1\n0\n0'
    [[ $output == *'0600'* ]]
    [ "$(wc -l < "$TEST_ROOT/checks")" -eq 3 ]
}

@test "SSH removal is local, scoped to the three managed files and deferred until Save" {
    ssh_editor_fixture
    run "${edit[@]}" <<< "$add"$'y\ny\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    touch "$keys/unrelated"
    run "${edit[@]}" <<< $'10\n4\n1\ny\n0\n0\n2'
    [ -s "$keys/id_ed25519" ]
    run "${edit[@]}" <<< $'10\n4\n1\ny\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'authorized_keys'* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.ssh_connections.offsite==null'
    [ ! -e "$keys/id_ed25519" ] && [ ! -e "$keys/id_ed25519.pub" ] && [ ! -e "$keys/known_hosts" ]
    [ -e "$keys/unrelated" ]
    [ "$(wc -l < "$TEST_ROOT/checks")" -eq 1 ]
    [ "$(wc -l < "$TEST_ROOT/install")" -eq 1 ]
}

@test "SSH setup rejects symlinks before writing or contacting a server" {
    ssh_editor_fixture
    (umask 077; mkdir -p "${keys%/*}")
    ln -s "$TEST_ROOT/src" "$keys"
    run "${edit[@]}" <<< "$add"$'0\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'unsafe'* ]]
    [ ! -e "$TEST_ROOT/src/id_ed25519" ] && [ ! -e "$TEST_ROOT/scans" ]
    unchanged
}

@test "an inline SSH connection checks the destination and rejects an inaccessible directory" {
    ssh_editor_fixture
    run "${edit[@]}" <<< $'6\n1\n11\na\n2\nnightly\n1\noffsite\nvault\n\nbackupuser\ny\ny\n/denied\n0\n2\n/allowed\n0\n0\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'must exist, be writable'*'Remote destination is accessible'* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.ssh_connections.offsite.port==22 and
        .jobs[0].copies[0].destination=="/allowed"'
}

@test "an SSH file symlink blocks removal and leaves both the target and the connection intact" {
    ssh_editor_fixture
    run "${edit[@]}" <<< "$add"$'y\ny\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    mv "$keys/known_hosts" "$TEST_ROOT/trust"
    ln -s "$TEST_ROOT/trust" "$keys/known_hosts"
    run "${edit[@]}" <<< $'10\n4\n1\n0\n0'
    [[ $output == *unsafe* ]]
    [ -s "$TEST_ROOT/trust" ]
    [ -s "$keys/id_ed25519" ]
    yq -e '.ssh_connections.offsite.host=="vault"' "$BACKUP_CONFIG"
}

@test "offline pull wizard saves a new connection, edits remote paths and protects referenced keys" {
    ssh_editor_fixture
    run "${edit[@]}" <<< $'6\na\nvps\n7\n02:00\n3\n2\nremote\nvault\n2222\nreader\n/srv/data files\n\n/store\na\n12\na\nprepare\n4\n1\n0\n0\n0\ny\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'Remote source'*'Local mirror'*'pull'* ]]
    [ ! -e "$TEST_ROOT/scans" ]
    run "${edit[@]}" <<< $'10\n4\n1\n0\n6\n2\n17\n3\n1\n4\n1\n/other files\n0\n0\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'in use'* ]]
    yq -o=json "$BACKUP_CONFIG" | jq -e --slurpfile old <(yq -o=json "$TEST_ROOT/original") '
        .jobs[0]==$old[0].jobs[0] and .defaults==$old[0].defaults and
        .ssh_connections.remote=={host:"vault",port:2222,username:"reader"} and
        .jobs[1]=={name:"vps",schedule:"0 2 * * *",source_connection:"remote",
        sources:["/other files"],destination:"/store",pre_commands:[{command:"prepare",run_on:"source"}]}'
    [ ! -e "$TEST_ROOT/checks" ]
}

@test "pull wizard can install a key inline and explicitly probe the source" {
    ssh_editor_fixture
    run "${edit[@]}" <<< $'6\na\nserver\n1\n3\n1\noffsite\nvault\n2222\nbackupuser\ny\ny\n/src\n\n/store\na\n18\n0\ny\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    [[ $output == *'Remote source is readable'* ]]
    [ -s "$keys/id_ed25519" ]
    yq -e '.jobs[1].source_connection=="offsite"' "$BACKUP_CONFIG"
}

@test "choosing pull can override inherited SSH copies for that job alone" {
    cat >> "$BACKUP_CONFIG" <<'YAML'
ssh_connections:
  box: {host: box, username: backup}
YAML
    yq -i '.defaults.copies=[{"name":"push","connection":"box","destination":"/offsite"}]' "$BACKUP_CONFIG"
    run "${edit[@]}" <<< $'6\na\nremote\n1\n3\ny\n1\n/data\n\n/store\ny\n0\n9\ny\n0'
    [ "$status" -eq 0 ]
    yq -o=json "$BACKUP_CONFIG" | jq -e '.jobs[1].source_connection=="box" and .jobs[1].copies==[] and
        .jobs[0].copies==null and .defaults.copies[0].connection=="box"'
}
