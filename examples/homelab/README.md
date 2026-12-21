# Homelab backup

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

This stack mirrors documents every 30 minutes, mirrors application data at 03:00, and exports MariaDB every two hours. The application retains seven local archives, ten external copies, and, after setup, twenty-one SSH copies. The database retains twelve local archives. Logs remain for fourteen days and the default space reserve is 2048 MiB.

Point the read-only source bind at existing data or prepare the optional samples.

```bash
base=/srv/backupeverything/homelab
sudo install -d "$base/source/"{documents,application}
printf 'Test document\n' | sudo tee "$base/source/documents/example.txt"
printf 'Test application data\n' | sudo tee "$base/source/application/example.txt"
```

Prepare the export directory and mount the external drive. Confirm it is the intended filesystem before writing the marker.

```bash
base=/srv/backupeverything/homelab
sudo install -d "$base/exports"
findmnt --mountpoint /mnt/backup-ssd &&
  printf 'demo-backup-ssd-01\n' | sudo tee /mnt/backup-ssd/.backupeverything-drive
cp .env.example .env
chmod 0600 .env
```

- Attach `$base/exports` to the `mariadb` container at `/exports` read-write and supply the protected client option file at `/run/secrets/backup.cnf`. See [the database example](../databases/README.md).
- Create `/srv/backupeverything/homelab` on the remote server for a dedicated user. Run `docker compose run --rm --build configurator` and follow [the SSH example](../remote-backup/README.md) to create and test `offsite`. Add the commented SSH copy to `application` through the editor with this remote path and retention 21. Save before startup. The connection uses `./data/ssh`.
- Set the TLS broker address in `config.yaml` and the credentials in `.env`. The broker certificate must be trusted by the image or a mounted host CA file specified in `mqtt.tls.ca_file`.
- Prepare the local output mount directories before startup. The external drive, SSH material, source, and exports must already exist. The Docker socket is used for the MariaDB hook.

```bash
sudo install -d "/srv/backupeverything/homelab/"{backups,archives,logs}
docker compose up -d --build
docker compose exec backup backup --all
sudo find "$base/archives" /mnt/backup-ssd/homelab -type f -name '*.tar.gz'
docker compose logs --tail=100 backup
```

Application deletions affect its mirror subtree. Source, database-export or archive failures fail the job. A failed external or SSH copy yields partial and the other copy is still attempted. MQTT failures are logged separately. Inspect `backup/homelab/status` for the combined report.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
