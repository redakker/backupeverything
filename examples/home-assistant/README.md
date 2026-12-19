# Home Assistant monitoring

This example enables [MQTT Discovery](../../README.homeassistant.md) for `homelab`. Use the [native dashboards and alerts](../homeassistant/) directly. The older manual configuration below is an alternative. Disable Discovery before using that file to avoid duplicate entities. Configure TLS before sending credentials across an untrusted network.

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

The service backs up `source` daily at 03:00 and publishes its job and aggregate status to the existing MQTT broker. It keeps one current mirror. Prepare the local backup and log mount directories before startup.

Point the read-only source bind at existing data or prepare an optional sample source.

```bash
base=/srv/backupeverything/home-assistant
sudo install -d "$base/source"
printf 'Test document\n' | sudo tee "$base/source/example.txt"
```

```bash
cp .env.example .env
chmod 0600 .env
```

Set the broker hostname in `config.yaml` and fill in the broker credentials in `.env`. Configure Home Assistant to use that broker and merge the keys in [home-assistant.yaml](home-assistant.yaml) into your configuration. If `automation: !include automations.yaml` is already configured, append the two automation list entries to that file. Check the entity ID in the overdue automation, especially if Home Assistant added a suffix.

```bash
base=/srv/backupeverything/home-assistant
sudo install -d "/srv/backupeverything/home-assistant/"{backups,logs}
docker compose up -d --build
docker compose exec backup backup --job documents
sudo find "$base/backups/documents" -type f
```

Check the values in Home Assistant under **Developer Tools → States**. The alerts distinguish a failed or partial run, disk space, missing external mount, and unreachable SSH endpoint. The overdue check alerts when a complete success is more than 26 hours old, including when a job has never succeeded. Broker outages leave the disk backup operational.

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
