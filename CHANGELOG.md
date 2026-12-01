# Changelog

## Unreleased

- Simplified first startup to `docker compose up -d --build` after configuring the source and output binds.
- Enabled Compose creation of ordinary local output directories. Source, configuration, credential, and filesystem identity binds still require existing paths.

## 0.1.0

- Added the Bash backup engine, configuration validation, and Supercronic scheduling.
- Added incremental mirrors, hooks, verified tar.gz archives, local and SSH copies, and per-destination retention.
- Added mount and disk checks, dry-run, per-run logs, persistent status, MQTT reporting, and Home Assistant examples.
- Added Debian-based Docker and Compose deployment, Bats tests, and CI and release workflows.
