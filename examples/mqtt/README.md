# MQTT monitoring

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

The `documents` job mirrors `source` daily at 03:00 and publishes to `backup/demo/jobs/documents` and `backup/demo/status`. Prepare the local backup and log mount directories before startup. This example keeps one current mirror and requires a reachable MQTT broker and valid credentials.

Point the read-only source bind at existing data or prepare an optional sample source.

```bash
base=/srv/docker-backup-demo/mqtt
sudo install -d "$base/source"
printf 'Test document\n' | sudo tee "$base/source/example.txt"
```

```bash
cp .env.example .env
chmod 0600 .env
```

Set `host` in `config.yaml` to the actual broker address and fill in the credentials in `.env`. Use TLS if the link needs transport protection and follow the [MQTT guide](../../README.md#mqtt-monitoring) for CA and port configuration.

```bash
base=/srv/docker-backup-demo/mqtt
sudo install -d "/srv/docker-backup-demo/mqtt/"{backups,logs}
docker compose up -d --build
docker compose exec backup backup --job documents
docker compose logs --tail=80 backup
sudo find "$base/backups/documents" -type f
```

Subscribe with an authorized account using the command in the MQTT guide. Broker unavailability is logged while backups continue. Backup failures are still written to persistent state and the run log.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
