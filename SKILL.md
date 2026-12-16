---
name: backupeverything
description: Project-specific safety, configuration integrity, compatibility, and testing requirements for backupeverything development. Use when implementing or modifying backup logic, configuration handling, Bash scripts, Docker integration, validation, or filesystem operations.
---

# Backupeverything Development Safety

## Authoritative sources

Before implementing changes, inspect:

- AGENTS.md
- scripts/lib/config.sh
- scripts/lib/config.jq
- scripts/backup.sh
- Existing configuration examples
- Existing automated tests
- Relevant Dockerfiles and Compose files

The existing configuration schema and backup engine are authoritative.

Never introduce a second independent configuration schema.

## Configuration integrity

- Preserve omitted fields and explicit values.
- Preserve false, zero, and empty lists.
- Preserve recursive mapping inheritance.
- Preserve list replacement semantics.
- Never save normalized runtime configuration as the original editable configuration.
- Validate configuration candidates before replacing production files.
- Preserve existing configurations on failure.
- Use atomic file replacement where appropriate.
- Protect against concurrent configuration modifications.
- Never silently discard unsupported configuration fields.

## Bash safety

- Quote variable expansions correctly.
- Never evaluate user-provided shell expressions.
- Never source YAML or untrusted environment files.
- Use secure temporary files.
- Clean up temporary resources on exit and interruption.
- Handle expected failures explicitly.
- Keep structured output separate from human-readable messages.
- Do not introduce unnecessary runtime dependencies.

## Backup safety

- Never weaken existing backup protection mechanisms.
- Never execute backup hooks during configuration editing or validation.
- Never modify real backup data during tests.
- Never create, delete, or overwrite backup destinations merely to validate configuration.
- Preserve mount protection and sentinel validation.
- Treat destructive filesystem operations as high-risk operations.

## Docker compatibility

Preserve support for both published image variants:

- ghcr.io/redakker/backupeverything:latest
- ghcr.io/redakker/backupeverything:latest-legacy

The legacy deployment target includes:

- Debian 9
- Linux kernel 4.9
- Docker Engine 19.03.15
- Docker API 1.40
- Docker Compose v2.20.3

Do not introduce modern Docker features without checking compatibility or providing an appropriate fallback.

Do not change existing image publication, rollback, tagging, or cleanup behavior without explicit authorization.

## Testing

- Reuse existing Bats and ShellCheck infrastructure.
- Test failure scenarios, not only successful operations.
- Test configuration round trips.
- Test inheritance and explicit overrides.
- Test filesystem permission failures.
- Test interrupted and cancelled operations.
- Use isolated temporary directories.
- Verify both modern and legacy image integration where possible.
- Never claim that unexecuted tests passed.

## Documentation

- Keep English documentation authoritative.
- Keep README.md and README.hu.md technically synchronized.
- Write natural Hungarian technical documentation.
- Preserve existing documentation conventions.

## Completion

Before declaring a task complete:

1. Review the implementation against the original requirements.
2. Run relevant automated tests.
3. Run ShellCheck.
4. Verify configuration compatibility.
5. Verify relevant Docker builds and integration tests.
6. Review potential data-loss scenarios.
7. Report actual test results and remaining limitations.

Do not commit, push, publish, or release changes without explicit authorization.