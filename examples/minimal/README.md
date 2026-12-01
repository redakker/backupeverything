# Simple directory backup

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

This example uses selective mounts. The `documents` job mirrors one directory at minute 0 of each hour and preserves extra files in the mirror. The [root quick start](../../README.md#quick-start) uses a single host-tree bind.

For an optional demo, prepare the sample source. To use your own files, point the configuration and the read-only source bind at an existing directory.

```bash
sudo install -d /srv/docker-backup-demo/source
printf 'Test document\n' | sudo tee /srv/docker-backup-demo/source/hello.txt
```

Create the destination directory before starting the service. Run logs are stored in the state volume.

```bash
sudo install -d /srv/docker-backup-demo/backups/documents
docker compose up -d --build
docker compose exec backup backup --job documents
sudo cat /srv/docker-backup-demo/backups/documents/srv/docker-backup-demo/source/hello.txt
```

The final command reads the demo file from the mirror. If synchronization fails, inspect the job log and retry after correcting the error.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
