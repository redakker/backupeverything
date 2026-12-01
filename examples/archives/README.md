# Compressed archives

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

The `documents` job mirrors `source` and creates a verified tar.gz every day at 03:00. Prepare the local output mount directories before startup. The archive directory retains five completed versions.

Use an existing read-only source bind or prepare a sample source for the optional demo.

```bash
base=/srv/docker-backup-demo/archives
sudo install -d "$base/source"
printf 'Test document\n' | sudo tee "$base/source/example.txt"
```

```bash
base=/srv/docker-backup-demo/archives
sudo install -d "/srv/docker-backup-demo/archives/"{backups,archives,logs}
docker compose up -d --build
docker compose exec backup backup --job documents
sudo find "$base/archives/documents" -name 'documents_*.tar.gz' -exec tar -tzf '{}' \;
```

Files appear in `archives/documents/` as `documents_YYYY-MM-DD_HH-MM-SS_EPOCHNANO_RANDOM.tar.gz`. Failed archive creation leaves previous completed archives in place. See the [restoration guide](../../README.md#restoring-backups) for extraction and integrity checks.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
