# External drive copy

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

At 03:00 the `documents` job mirrors `source`, verifies an archive, and copies it to `/mnt/backup-ssd/backupeverything`. Prepare the local output mount directories before startup. The local archive retains five versions and the drive retains ten.

Point the read-only source bind at existing data or prepare an optional sample source.

```bash
base=/srv/backupeverything/external-drive
sudo install -d "$base/source"
printf 'Test document\n' | sudo tee "$base/source/example.txt"
```

Mount the external drive at `/mnt/backup-ssd` before startup. Confirm it is the intended filesystem before writing the marker. Compose uses `create_host_path: false` for the drive.

```bash
findmnt --mountpoint /mnt/backup-ssd &&
  printf 'demo-backup-ssd-01\n' | sudo tee /mnt/backup-ssd/.backupeverything-drive
```

```bash
sudo install -d "/srv/backupeverything/external-drive/"{backups,archives,logs}
docker compose up -d --build
docker compose exec backup backup --job documents
sudo find /mnt/backup-ssd/backupeverything -name 'documents_*.tar.gz'
```

If the bind source is absent, Compose fails. If the mountpoint exists on the system disk without the drive marker, the copy fails, the primary archive stays available, and the job is partial. Recreate the service after mounting or replacing the drive so its bind points at the current filesystem.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
