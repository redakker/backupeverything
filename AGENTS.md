# Agent guide

## Project map

- backupeverything is a Bash application for Linux. Keep dependencies minimal and reuse existing shell functions and CLI tools.
- `scripts/backup.sh` handles manual runs and validation. `scripts/entrypoint.sh` initializes Supercronic and the validated configuration snapshot. `scripts/healthcheck.sh` checks scheduler health.
- `scripts/lib/config.jq` defines the schema and default merging. The other libraries handle filesystem checks, job execution, transfers, reporting, and retention.
- Read [DESIGN.md](DESIGN.md) for runtime contracts and the [English README](README.md) or [Hungarian README](README.hu.md) for operator-facing behavior. Keep examples and documentation aligned with changes.

## Backup safety

- Keep local paths in YAML absolute within the selected host tree. Translate them through `HOST_ROOT` at the filesystem boundary. Use an empty `HOST_ROOT` for direct Linux execution.
- Keep mount coverage, writability, path overlap, symlink, and mount identity checks in place. In Docker, a protected external filesystem requires the expected visible mount and a matching sentinel on that mount.
- Keep each rsync operation scoped to its source subtree. Validate all required sources before writing to the mirror. Deletion stays opt-in. Preserve verified archive staging and per-destination retention.
- Keep dry runs free of writes, hooks, and status publication. Scheduled and manual runs in the service use its validated configuration snapshot. Preserve the job locking order and advance the last-success timestamp only on success.

## Deployment and documentation

- Keep job settings in `config.yaml`. The default Compose file mounts the host's `/` at `/host`. `BACKUP_HOST_ROOT` in `.env` can narrow the host tree while keeping the same paths in YAML.
- Keep Compose host-path creation disabled. Require `force: true` for missing configured local destinations. Sources, explicit log directories, and bind roots must already exist. Keep dry runs and validation read-only.
- Mount the configuration read-only. Keep state and default run logs in a named volume. Use explicit read-only source binds in selective examples. Keep direct Docker socket binds limited to examples that need them.
- Maintain `README.md` in English and `README.hu.md` in Hungarian. Apply changes to operator-facing behavior, configuration options, examples, and instructions to both versions in the same change.
- When changing the default Compose file or minimal configuration, update the matching quick-start YAML snippets in both README files. `tests/check.sh` compares them against the shipped files.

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

## Documentation language and localization

- English documentation is the canonical source of technical information.
- Hungarian documentation must read as original technical writing by a native Hungarian software developer, not as a literal translation from English.
- Prioritize natural Hungarian sentence structure, readability, and idiomatic phrasing.
- Preserve commonly used English technical terminology where Hungarian translations would sound unnatural.
- Use a professional, direct, informal second-person singular tone in Hungarian.
- Avoid bureaucratic language, forced localization, literal translations, and unnecessary Anglicisms.
- Preserve all technical information, configuration keys, default values, commands, code examples, warnings, and limitations.
- Keep English and Hungarian documentation semantically synchronized, but do not require sentence-by-sentence correspondence.
- Review Hungarian documentation independently for linguistic quality before comparing it with the English source for technical completeness.
- Use the existing reviewed `README.hu.md` as the style reference for future Hungarian documentation.
