#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
shellcheck -ax -P SCRIPTDIR scripts/backup.sh
shellcheck -x -P SCRIPTDIR backupeverything-config.sh
# The entrypoints share libraries with backup.sh, which checks their sourced bodies above.
shellcheck -x -P SCRIPTDIR scripts/entrypoint.sh scripts/healthcheck.sh tests/check.sh
shellcheck -x -P SCRIPTDIR scripts/lib/storage.sh
cat scripts/lib/retention.sh scripts/lib/remote.sh | shellcheck -s bash -
shellcheck -s bash tests/fixtures/common.bash
shellcheck tests/unit/*.bats tests/integration/*.bats tests/docker/*.bats

while IFS= read -r -d '' yaml; do yq eval '.' -- "$yaml" >/dev/null; done \
    < <(find .github examples -type f -name '*.yaml' -print0)
# Check the uninterpolated Compose fallback.
# shellcheck disable=SC2016
yq -e '(.services.backup.volumes[] | select(.target == "/host") | .source) == "${BACKUP_HOST_ROOT:-/}"' \
    docker-compose.yaml >/dev/null
for compose in docker-compose.yaml examples/*/docker-compose.yaml; do
    yq -e '.services.backup.volumes | map(select(tag == "!!map")) | map(select(.type == "bind")) |
        map(.bind.create_host_path == false) | all' -- "$compose" >/dev/null
    # shellcheck disable=SC2016
    yq -e '(.services.backup.build.target == "runtime") and
        (.services.backup.build.args.BACKUP_BASE_IMAGE == "${BACKUP_BASE_IMAGE:-debian:trixie-slim}")' \
        -- "$compose" >/dev/null
done
# The published-image deployment uses the same mounts, state, and runtime settings as the local build.
# shellcheck disable=SC2016
yq -e '.services.backup.image == "${BACKUP_IMAGE:-ghcr.io/redakker/backupeverything:latest-legacy}"' \
    docker-compose.image.example.yaml >/dev/null
cmp <(yq -o=json 'del(.services.backup.build,.services.configurator.build)' docker-compose.yaml) \
    <(yq -o=json 'del(.services.backup.image,.services.configurator.image)' docker-compose.image.example.yaml)

for compose in docker-compose*.yaml examples/*/docker-compose.yaml; do
    config_dir=.
    # Check literal interpolation in the main deployments. Selective examples use local fixtures.
    # shellcheck disable=SC2016
    [[ $compose == examples/* ]] || config_dir='${BACKUP_CONFIG_DIR:-.}'
    yq -o=json '.' "$compose" | jq -e --arg dir "$config_dir" '
      .services.backup as $backup | .services.configurator |
      ([$backup.volumes[]|strings]==["./data:/data"]) and
      .profiles==["tools"] and .entrypoint==["/usr/local/bin/backup-config"] and
      .command==["--config","/config/config.yaml"] and
      .image==$backup.image and .build==$backup.build and
      .volumes==["./data:/data",{type:"bind",source:$dir,target:"/config",bind:{create_host_path:false}}] and
      ([$backup.volumes[] | objects | select(.target=="/app/config.yaml")] ==
        [{type:"bind",source:($dir+"/config.yaml"),target:"/app/config.yaml",read_only:true,bind:{create_host_path:false}}]) and
      .network_mode==null and .logging.driver=="none" and .restart=="no" and .stdin_open and .tty and
      .healthcheck.disable and (.privileged or .depends_on or .ports or .env_file|not)' >/dev/null
done

# Exercise real edits, including the database heredocs and all inherited fields.
roundtrip=$(mktemp -d)
trap 'rm -rf -- "${roundtrip:?}"' EXIT
for config in config.example.yaml examples/*/config.yaml; do
    HOST_ROOT='' bash scripts/backup.sh --config "$config" --validate
    cp -- "$config" "$roundtrip/config.yaml"
    HOST_ROOT='' bash backupeverything-config.sh --config "$roundtrip/config.yaml" \
        <<< $'1\n1\nroundtrip\n0\n9\ny\n0' > "$roundtrip/output"
    HOST_ROOT='' bash scripts/backup.sh --config "$roundtrip/config.yaml" --validate
    cmp <(yq -o=json '.' "$config" | jq -S '.name="roundtrip"') \
        <(yq -o=json '.' "$roundtrip/config.yaml" | jq -S .)
done

for readme in README.md README.hu.md; do
    for pair in '1:examples/minimal/config.yaml' '2:docker-compose.yaml'; do
        awk -v wanted="${pair%%:*}" '
            /^\x60\x60\x60yaml$/ { block++; active=1; next }
            /^\x60\x60\x60$/ { active=0 }
            active && block==wanted { print }
        ' "$readme" | cmp -- "${pair#*:}" - || {
            printf 'YAML example in %s must match %s\n' "$readme" "${pair#*:}" >&2
            exit 1
        }
    done
    # Keep both central-server walkthroughs runnable with the selective binds.
    awk '/^name: central$/ {active=1} /^```$/ {active=0} active' "$readme" > "$roundtrip/pull.yaml"
    cmp <(yq -o=json '.' examples/pull-backup/config.yaml) <(yq -o=json '.' "$roundtrip/pull.yaml")
done

# Match every YAML reference (including templates) to the shipped Discovery IDs.
jq -nr -L scripts/lib 'include "discovery";
  ["homelab","asgard","munkanaplo-server"][] as $id |
  {status:{version:"test"},jobs:{documents:{}},storage:{"documents-mirror":{}}} |
  discovery("backupeverything/v1/"+$id;{monitoring:{instance_id:$id,heartbeat_interval:60},
    homeassistant:{discovery_prefix:"homeassistant"}}) | .value.default_entity_id' > "$roundtrip/ids"
grep -hoE '(binary_sensor|sensor)\.be_[a-z0-9_]+' examples/homeassistant/*.yaml |
    sort -u > "$roundtrip/references"
while IFS= read -r entity; do
    grep -Fxq "$entity" "$roundtrip/ids" || { echo "Missing entity $entity" >&2; exit 1; }
done < "$roundtrip/references"
for dashboard in examples/homeassistant/dashboard*.yaml; do
    yq -e '.views[0].cards | length > 0' "$dashboard" >/dev/null
done
yq -e 'length == 6' examples/homeassistant/automations.yaml >/dev/null

for guide in README.homeassistant.md README.homeassistant.hu.md; do
    awk '/^```yaml$/ {active=1; next} /^```$/ {active=0} active' "$guide" > "$roundtrip/mqtt.yaml"
    yq eval-all 'select(fileIndex == 0) * select(fileIndex == 1)' examples/minimal/config.yaml "$roundtrip/mqtt.yaml" > "$roundtrip/config.yaml"
    HOST_ROOT='' bash scripts/backup.sh --config "$roundtrip/config.yaml" --validate
    yq -o=json '.' "$roundtrip/config.yaml" | jq -es --arg tz UTC -f scripts/lib/config.jq |
        jq -e '.mqtt.monitoring.enabled and .mqtt.homeassistant.enabled' >/dev/null
    awk '/^```json$/ {active=1; next} /^```$/ {active=0} active' "$guide" |
        jq -es 'length==4 and .[0].online and .[1].health=="healthy" and .[2].status=="success" and .[3].available' >/dev/null
done
