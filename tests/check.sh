#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
shellcheck -ax -P SCRIPTDIR scripts/backup.sh
# The entrypoints share libraries with backup.sh, which checks their sourced bodies above.
shellcheck -x -P SCRIPTDIR scripts/entrypoint.sh scripts/healthcheck.sh tests/check.sh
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
    yq -e '.services.backup.volumes | map(select(.type == "bind")) |
        map(.bind.create_host_path == false) | all' -- "$compose" >/dev/null
    # shellcheck disable=SC2016
    yq -e '(.services.backup.build.target == "runtime") and
        (.services.backup.build.args.BACKUP_BASE_IMAGE == "${BACKUP_BASE_IMAGE:-debian:trixie-slim}")' \
        -- "$compose" >/dev/null
done
# The pull-based deployment uses the same mounts, state, and runtime settings as the local build.
# shellcheck disable=SC2016
yq -e '.services.backup.image == "${BACKUP_IMAGE:-ghcr.io/redakker/backupeverything:latest-legacy}"' \
    docker-compose.image.example.yaml >/dev/null
cmp <(yq -o=json 'del(.services.backup.build)' docker-compose.yaml) \
    <(yq -o=json 'del(.services.backup.image)' docker-compose.image.example.yaml)

for config in config.example.yaml examples/*/config.yaml; do
    HOST_ROOT='' bash scripts/backup.sh --config "$config" --validate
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
done
