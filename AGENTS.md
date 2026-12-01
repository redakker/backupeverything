# Agent guide

## Project map

- Docker Backup is a Bash application for Linux. Keep dependencies minimal and reuse existing shell functions and CLI tools.
- `scripts/backup.sh` handles manual runs and validation. `scripts/entrypoint.sh` initializes Supercronic and the validated configuration snapshot. `scripts/healthcheck.sh` checks scheduler health.
- `scripts/lib/config.jq` defines the schema and default merging. The other libraries handle filesystem checks, job execution, transfers, reporting, and retention.
- Read [DESIGN.md](DESIGN.md) for runtime contracts and [README.md](README.md) for operator-facing behavior. Keep examples and documentation aligned with changes.

## Backup safety

- Keep local paths in YAML as absolute paths on the Docker host. Translate them through `HOST_ROOT` at the filesystem boundary. Use an empty `HOST_ROOT` for direct Linux execution.
- Keep mount coverage, writability, path overlap, symlink, and mount identity checks in place. In Docker, a protected external filesystem requires the expected visible mount and a matching sentinel on that mount.
- Keep each rsync operation scoped to its source subtree. Validate all required sources before writing to the mirror. Deletion stays opt-in. Preserve verified archive staging and per-destination retention.
- Keep dry runs free of writes, hooks, and status publication. Scheduled and manual runs in the service use its validated configuration snapshot. Preserve the job locking order and advance the last-success timestamp only on success.

## Deployment and documentation

- Keep first startup to `docker compose up -d --build` after the user copies and edits `config.yaml` and adjusts the corresponding binds. Treat manual validation, dry-run, and sample data setup as optional.
- Use explicit `bind.create_host_path: true` only for ordinary local output directories or optional local bind-mounted state. Keep it `false` for sources, configuration, SSH material, secrets, external and network mounts, and any destination requiring mount identity checks.
- Keep the default source and config binds read-only, state in a Docker-managed named volume, and Docker socket access limited to examples that need it.
- If changing the default Compose file or minimal configuration, update the matching YAML snippet in the README quick start. `tests/check.sh` compares the first two YAML blocks against the shipped files.

## Verification

Run from the repository root in Linux, or from WSL with Docker and Compose available. Use isolated fixture paths for tests. The Docker suite includes a real scheduled run and can take over a minute.

```bash
docker build -t docker-backup:local .
docker build --target test -t docker-backup:test .
docker run --rm -v "$PWD:/repo:ro" docker-backup:test bash /repo/tests/check.sh
docker run --rm docker-backup:test
bats --print-output-on-failure tests/docker
```

`tests/check.sh` covers ShellCheck, shipped configuration and bind policy, and documentation snippets. The test image runs the unit and service integration suites. Run the Docker suite on the Linux host with Bats, Docker, and Compose. See [CI](.github/workflows/ci.yaml) for example Compose validation.

Use temporary test data and preserve existing workspace changes. Report which checks ran and any verification limits. Publication, remote pushes, and license selection require explicit user authorization.
