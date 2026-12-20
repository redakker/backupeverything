# Remote SSH backup

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

At 03:00 the `documents` job updates its local mirror and sends a verified tar.gz to the SSH alias `backup-server`. The server keeps the newest fourteen archives. The container needs space for one temporary archive in `/tmp` and removes it after the transfer. No local archive bind or `archive.force` setting is needed. Prepare the read-only source, `./ssh`, and the local output mount directories before startup.

For plain files, set `compress: false` on `offsite`. Rsync copies each mirrored entry into the existing remote directory using the same relative path. The default `sync.delete: false` keeps extra files. Setting it to `true` also deletes remote-only files within each synchronized directory, subject to the exclusion rules. Dry runs skip SSH. Plain copies ignore `retention_count` and leave existing archives alone.

Point the source bind at existing data or prepare an optional sample source.

```bash
base=/srv/backupeverything/remote-backup
sudo install -d "$base/source"
printf 'Test document\n' | sudo tee "$base/source/example.txt"
```

Prepare the SSH directory and key.

```bash
install -d -m 0700 ssh
ssh-keygen -t ed25519 -N '' -f ssh/id_ed25519
```

Authorize `ssh/id_ed25519.pub` for the dedicated remote user `backup`. On the remote server, create `/srv/backupeverything/remote` with that user as owner, mode 0700. Install OpenSSH server, rsync, Bash, and GNU coreutils there. Put the server key confirmed through an independent trusted channel into `ssh/known_hosts` under the name `backup-server`. Create `ssh/config` and replace `actual.server.example` with the server name.

```sshconfig
Host backup-server
    HostName actual.server.example
    HostKeyAlias backup-server
    IdentityFile /root/.ssh/id_ed25519
    IdentitiesOnly yes
```

```bash
chmod 0600 ssh/config ssh/known_hosts
sudo install -d "/srv/backupeverything/remote-backup/"{backups,logs}
docker compose up -d --build
```

Optionally check the SSH connection and verify a manual backup.

```bash
docker compose exec -T backup ssh -o BatchMode=yes -o StrictHostKeyChecking=yes backup@backup-server 'test -w /srv/backupeverything/remote && command -v rsync bash sha256sum df'
docker compose exec backup backup --job documents
docker compose exec -T backup ssh -o BatchMode=yes -o StrictHostKeyChecking=yes backup@backup-server 'find /srv/backupeverything/remote -maxdepth 1 -name "documents_*.tar.gz" -print'
```

For plain rsync, check the sample with the following command.

```bash
docker compose exec -T backup ssh -o BatchMode=yes -o StrictHostKeyChecking=yes backup@backup-server 'cat /srv/backupeverything/remote/srv/backupeverything/remote-backup/source/example.txt'
```

The local mirror remains available after an SSH failure. The run reports `partial`. Previous remote archives remain available, while a plain rsync can leave some files updated before a failure.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
