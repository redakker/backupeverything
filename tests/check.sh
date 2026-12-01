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
for compose in docker-compose.yaml examples/*/docker-compose.yaml; do
    # In the shipped examples, only these ordinary local output roots may be created.
    yq -e '.services.backup.volumes | map(select(.type == "bind")) |
        map(.bind.create_host_path == (.source | test("^/srv/docker-backup-demo/(.*/)?(backups|archives|logs)$"))) |
        all' -- "$compose" >/dev/null
done
for config in config.example.yaml examples/*/config.yaml; do
    HOST_ROOT='' bash scripts/backup.sh --config "$config" --validate
done

for pair in '1:examples/minimal/config.yaml' '2:docker-compose.yaml'; do
    awk -v wanted="${pair%%:*}" '
        /^\x60\x60\x60yaml$/ { block++; active=1; next }
        /^\x60\x60\x60$/ { active=0 }
        active && block==wanted { print }
    ' README.md | cmp -- "${pair#*:}" -
done
