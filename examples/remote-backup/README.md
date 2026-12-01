# Remote SSH backup

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

At 03:00 the `documents` job mirrors `source` and keeps five local archives. It copies each verified archive to `backup-server`, an SSH alias, where the newest fourteen archives are kept. Compose mounts the source and `./ssh` read-only and the `backups`, `archives`, and `logs` directories read-write.

```bash
base=/srv/docker-backup-demo/remote-backup
sudo install -d "$base/"{source,backups,archives,logs}
printf 'Test document\n' | sudo tee "$base/source/example.txt"
install -d -m 0700 ssh
ssh-keygen -t ed25519 -N '' -f ssh/id_ed25519
```

Authorize `ssh/id_ed25519.pub` for the dedicated remote user `backup`. On the remote server, create `/srv/docker-backup/remote` with that user as owner, mode 0700. Install OpenSSH server, rsync, Bash, and GNU coreutils there. Put the server key confirmed through an independent trusted channel into `ssh/known_hosts` under the name `backup-server`. Create `ssh/config` and replace `actual.server.example` with the server name.

```sshconfig
Host backup-server
    HostName actual.server.example
    HostKeyAlias backup-server
    IdentityFile /root/.ssh/id_ed25519
    IdentitiesOnly yes
```

```bash
chmod 0600 ssh/config ssh/known_hosts
docker compose build
docker compose run --rm backup ssh -o BatchMode=yes -o StrictHostKeyChecking=yes backup@backup-server 'test -w /srv/docker-backup/remote && command -v rsync bash sha256sum df'
docker compose up -d
docker compose exec backup backup --job documents
docker compose run --rm backup ssh -o BatchMode=yes -o StrictHostKeyChecking=yes backup@backup-server 'find /srv/docker-backup/remote -maxdepth 1 -name "documents_*.tar.gz" -print'
```

A connection, transfer, or verification error leaves previous remote archives in place and the job reports partial. A separate local primary archive remains available.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
