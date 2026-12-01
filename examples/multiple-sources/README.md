# Multiple directories in one job

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

The `mixed` job mirrors notes and photos at 02:00 every day into `backups/mixed`. The two sources share one read-only parent bind. `backups` and `logs` are writable. No optional dependencies or archives are used.

```bash
base=/srv/docker-backup-demo/multiple-sources
sudo install -d "$base/source/home/notes" "$base/source/srv/photos" "$base/backups" "$base/logs"
printf 'Test note\n' | sudo tee "$base/source/home/notes/example.txt"
printf 'Photo metadata\n' | sudo tee "$base/source/srv/photos/example.txt"
docker compose up -d --build
docker compose exec backup backup --job mixed
sudo find "$base/backups/mixed" -type f
```

Relative to `backups/mixed`, the default targets are `srv/docker-backup-demo/multiple-sources/source/home/notes/` and `srv/docker-backup-demo/multiple-sources/source/srv/photos/`. With `preserve_path: false`, the targets are `notes/` and `photos/`. Use an empty mirror when changing layout so you can verify the new tree before removing the old copy. The job fails before synchronization if either source is missing.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
