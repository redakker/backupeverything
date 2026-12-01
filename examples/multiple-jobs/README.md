# Independent job schedules

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

The jobs mirror `source/documents` every 30 minutes, `source/application` every two hours, and `source/system-config` Sundays at 04:00. They use distinct output directories under `backups`. Compose mounts `source` read-only and binds the local backup and log directories.

To try the optional demo, prepare its sample sources.

```bash
base=/srv/docker-backup-demo/multiple-jobs
sudo install -d "$base/source/"{documents,application,system-config}
printf 'Test document\n' | sudo tee "$base/source/documents/example.txt"
```

```bash
base=/srv/docker-backup-demo/multiple-jobs
sudo install -d "/srv/docker-backup-demo/multiple-jobs/"{backups,logs}
docker compose up -d --build
docker compose exec backup backup --list-jobs
docker compose exec backup backup --all
sudo find "$base/backups" -type f
```

There are no archives or additional dependencies. Each job keeps a mirror, with deletion off. A failing job leaves other jobs eligible to run. To change one frequency, edit its `schedule` and run `docker compose restart backup`.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
