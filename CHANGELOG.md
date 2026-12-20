# Changelog

## Unreleased

- SSH copies now support temporary tar.gz uploads by default and direct rsync with `compress: false`. Plain copies follow `sync.delete` per source. **Upgrade note** — SSH jobs stop writing to the implicit local archive directory. To keep that history going, set `archive.enabled: true` and specify the previous path in `archive.directory`. Existing archives stay in place.
- Add a terminal configuration editor with guided scheduling, inheritance-aware job and service settings, validated atomic saves and timestamped backups. Run `docker compose run --rm configurator` with either runtime image or use `backupeverything-config.sh` on Linux. Recreate the backup service after saving.
- Show save failures beside the editor prompt and check private staging permissions before writing. Set `BACKUP_CONFIG_DIR` in the main Compose deployments to store the configuration on a Linux filesystem when the checkout is on a Windows drive in WSL.
- Publish modern and legacy runtime images to GHCR after CI passes on main. Keep one rollback image per profile, prune unreachable manifests and provide a Compose example for deploying either profile.
- Add a Rocky Linux 8 build for Docker Engine 19.03 while keeping the Debian Trixie build as the default.
- Use `/srv/backupeverything` for the supplied example paths.
- Use `config.yaml` for backup settings. The default Compose mount starts at the host root and can be narrowed with `BACKUP_HOST_ROOT` in `.env`.
- Require explicit `force: true` to create a missing local destination. Sources and configured log directories must already exist. Default logs live in the state volume.

## 0.1.0

- Added the Bash backup engine, configuration validation, and Supercronic scheduling.
- Added incremental mirrors, hooks, verified tar.gz archives, local and SSH copies, and per-destination retention.
- Added mount and disk checks, dry-run, per-run logs, persistent status, MQTT reporting, and Home Assistant examples.
- Added Debian-based Docker and Compose deployment, Bats tests, and CI and release workflows.
