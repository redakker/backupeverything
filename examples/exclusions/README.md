# Exclusions and mirror deletion

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

The `application` job mirrors `source` into `backups/application/source` daily at 02:00. It excludes Git directories, the source-root cache subtree, and names ending in `.tmp`. Compose mounts the existing source read-only and binds the local backup and log directories.

Prepare a sample source for the optional deletion demo below.

```bash
base=/srv/docker-backup-demo/exclusions
sudo install -d "$base/source"
printf 'temporary demo file\n' | sudo tee "$base/source/remove-me.txt"
```

Start the service with `docker compose up -d --build`. To observe scoped deletion using the sample file, run the remaining commands.

```bash
base=/srv/docker-backup-demo/exclusions
sudo install -d "/srv/docker-backup-demo/exclusions/"{backups,logs}
docker compose up -d --build
docker compose exec backup backup --job application
sudo rm -- "$base/source/remove-me.txt"
docker compose exec backup backup --job application --dry-run
docker compose exec backup backup --job application
sudo find "$base/backups/application" -type f
```

Only `remove-me.txt` in the matching mirror subtree is deleted. Set `sync.delete: false` to preserve it on the next synchronization. A missing source blocks synchronization and deletion. Check the exit status and log if rsync reports a partial transfer.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
