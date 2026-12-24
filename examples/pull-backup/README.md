# Central pull backups

One scheduler collects two jobs from a VPS and one from a home server. The Compose file binds only the configuration, application data and local backup tree. The named state volume holds the logs.

1. From this directory, prepare `/srv/backupeverything/pulls` on the backup host and replace the example hosts, source paths and usernames in [config.yaml](config.yaml). Customize or remove the PostgreSQL job before starting.
2. Follow the [English](../../README.md#centralized-pull-backups) or [Hungarian](../../README.hu.md#központi-mentés-pull-módban) guide to grant read access and verify the host keys. Use **10 → 5** in the editor for each existing connection and **18** in each job to check source access.
3. Validate, preview and start the scheduler. The dry run makes no SSH connections.

```bash
docker compose run --rm --build configurator
docker compose run --rm --build backup backup --validate
docker compose run --rm backup backup --all --dry-run
docker compose up -d backup
docker compose exec backup backup --job websites
```

Check the mirror at `/srv/backupeverything/pulls/web/srv/web sites` and the archives under `/srv/backupeverything/pulls/web.archives/websites`. Test a restore into a separate directory.
