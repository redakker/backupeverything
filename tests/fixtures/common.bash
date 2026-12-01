setup_fixture() {
    APP=${APP:-/app/scripts}
    TEST_ROOT=$(mktemp -d)
    export HOST_ROOT='' BACKUP_CONFIG=$TEST_ROOT/config.yaml
    export BACKUP_STATE_DIR=$TEST_ROOT/state BACKUP_RUN_DIR=$TEST_ROOT/run
    # The Bats test files use this command array after loading the fixture.
    # shellcheck disable=SC2034
    BACKUP=(bash "$APP/backup.sh")
    mkdir -p "$TEST_ROOT/src/documents" "$TEST_ROOT/src/others" "$TEST_ROOT/out"
    printf 'first version\n' > "$TEST_ROOT/src/documents/note.txt"
    printf 'another file\n' > "$TEST_ROOT/src/file with spaces"
    cat > "$BACKUP_CONFIG" <<YAML
name: fixture
timezone: Europe/Budapest
logging:
  directory: $TEST_ROOT/logs
defaults:
  sync:
    min_free_space_mb: 0
jobs:
  - name: documents
    schedule: "0 * * * *"
    sources:
      - $TEST_ROOT/src/documents/
    destination: $TEST_ROOT/out/mirror
YAML
}

teardown_fixture() {
    # TEST_ROOT is created exclusively by mktemp for this test.
    rm -rf -- "${TEST_ROOT:?}"
}

read_state() { jq -er "$1" "$BACKUP_STATE_DIR/jobs/${2:-documents}.json"; }

wait_for_file() {
    local path=$1 i
    for ((i=0;i<100;i++)); do
        [[ -s $path ]] && return 0
        sleep .1
    done
    return 1
}
