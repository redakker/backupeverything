# Remote SSH backup

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

After you enable the SSH copy, at 03:00 the `documents` job updates its local mirror and sends a verified tar.gz to the named connection `offsite`. The server keeps the newest fourteen archives. The container needs space for one temporary archive in `/tmp` and removes it after the transfer. No local archive bind or `archive.force` setting is needed. Prepare the read-only source and the local output mount directories before startup.

For plain files, set `compress: false` on `offsite`. Rsync copies each mirrored entry into the existing remote directory using the same relative path. The default `sync.delete: false` keeps extra files. Setting it to `true` also deletes remote-only files within each synchronized directory, subject to the exclusion rules. Dry runs skip SSH. Plain copies ignore `retention_count` and leave existing archives alone.

Point the source bind at existing data or prepare an optional sample source.

```bash
base=/srv/backupeverything/remote-backup
sudo install -d "$base/source"
printf 'Test document\n' | sudo tee "$base/source/example.txt"
```

Prepare the remote server with OpenSSH, rsync, Bash and GNU coreutils. Create `/srv/backupeverything/remote` there and give the remote account (for example `backupuser`) write and search access. The local container runs as root. The remote user needs no root privileges.

```bash
sudo install -d "/srv/backupeverything/remote-backup/"{backups,logs}
docker compose run --rm --build configurator
```

1. Choose **10 SSH Connections → 2 Add SSH connection**. Use `offsite`, the server address, port and remote username. Verify the SHA256 fingerprint independently before accepting. If prompted, type the password directly into OpenSSH. See the [setup guide](../../README.md#ssh-connections) for verification and troubleshooting.
2. Select **3 Test SSH connection**, then return to the main menu. Choose **6 → documents → 11 → a → 2**, name the copy `offsite`, select the connection and enter `/srv/backupeverything/remote`. Set retention to 14. Going back checks the directory. Select **9** and confirm the save. The commented YAML shows the intended settings. Until you add the copy, the job only updates the local mirror.
3. Keep the private keys in the shared `./data/ssh` directory. Start the service and run a manual backup.

```bash
docker compose up -d --build
docker compose exec backup backup --job documents
```

On the server, check for a completed `documents_*.tar.gz` file in the remote directory or, for plain rsync, check `/srv/backupeverything/remote/srv/backupeverything/remote-backup/source/example.txt`.

The local mirror remains available after an SSH failure. The run reports `partial`. Previous remote archives remain available, while a plain rsync can leave some files updated before a failure.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
