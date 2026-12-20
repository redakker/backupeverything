# BackupEverything monitoring and Home Assistant

[Magyarul](README.homeassistant.hu.md) · [Installation](README.md) · [Example deployment](examples/home-assistant/)

The backup engine writes compact local statistics even without a broker. The optional scheduler worker reads those statistics, job reports and filesystem measurements and publishes MQTT snapshots. Home Assistant can register sensors from the same data. Neither MQTT nor Home Assistant is needed for backups. There is no listener, subscription or command API.

## Quick start

```yaml
mqtt:
  enabled: true
  host: mqtt.example.net
  tls:
    enabled: true
  username_env: BACKUP_MQTT_USERNAME
  password_env: BACKUP_MQTT_PASSWORD
  topic: backup/homelab
  monitoring:
    enabled: true
    instance_id: homelab
    heartbeat_interval: 60
  homeassistant:
    enabled: true
    discovery_prefix: homeassistant
```

1. Start with a working backup and an existing MQTT broker. Merge the block above into `config.yaml` or use **4 → MQTT settings** in the editor. For generic MQTT only, omit `homeassistant`. Both switches default to false. Monitoring requires enabled MQTT and an explicit ID. Discovery requires monitoring. Invalid optional sections warn and switch off the affected consumer. The original MQTT settings still undergo normal validation.
2. Use a distinct notification topic and instance ID per installation. IDs and the single-level Discovery prefix use 1–63 ASCII letters, digits, underscores or hyphens, beginning with a letter or digit. Keep IDs stable. The defaults are 60 seconds between heartbeats (10–3600) and `homeassistant` for Discovery.
3. Replace the hostname. Pass the two named variables into the backup container, for example via `env_file: .env` under `services.backup` as in the example deployment. Restrict the file to the operator. Compose substitution alone does not export variables. TLS defaults to port 8883 with certificate and hostname verification. For a private CA set `mqtt.tls.ca_file` to a readable host path with a read-only bind. The standalone example uses port 1883 without TLS. Enable TLS before sending credentials across an untrusted network.
4. Run `docker compose up -d --force-recreate backup` with an updated image. For local builds add `--build`. Use **Settings → Devices & services → MQTT** in Home Assistant with the same broker, Discovery enabled and the matching prefix. Look for **BackupEverything homelab**. Allow one heartbeat after reconnect. The older [manual sensors](examples/home-assistant/home-assistant.yaml) are optional and can duplicate discovered sensors.

## Broker permissions

Example Mosquitto ACL for the configuration above, using a dedicated publisher account. Give Home Assistant its own account with read access to state and Discovery and permissions for its own MQTT traffic. Protect the broker and data directory. IDs, schedules, capacity and backup activity reveal operational details. New topics contain no commands, paths, credentials or raw error text. Legacy notification topics and retain/QoS settings stay separate. Their error messages carry codes, with details in local logs.

```text
user backup_homelab
topic write backupeverything/v1/homelab/#
topic write homeassistant/sensor/be_homelab/+/config
topic write homeassistant/binary_sensor/be_homelab/+/config
topic write backup/homelab/status
topic write backup/homelab/jobs/+
topic write backup/homelab/events/+
```

## MQTT v1

Append each suffix below to `backupeverything/v1/<instance_id>/`. The worker sends QoS 1 at startup, on report changes and each heartbeat. Rapid updates may coalesce. A failed refresh retries the latest state at the interval without a backlog. Each monitoring publish has a timeout capped at three seconds plus a one-second kill grace. A standalone CLI run updates local statistics and standard notifications. Continuous monitoring runs in the scheduler.

| Suffix | Contents | Retained |
| --- | --- | --- |
| `heartbeat` | Boolean `online` and UTC `updated_at` | No |
| `status` | Instance snapshot | Yes |
| `jobs/<name>/state` | Configured job, including disabled jobs | Yes |
| `storage/<id>/state` | Local destination | Yes |

Storage IDs are `<job>-mirror`, `<job>-archive` and `<length of job name>-<job>-<copy name>-copy`. For example, `9-documents-usb-copy`. SSH storage is not polled. All snapshots have a UTC ISO 8601 `updated_at` string. Missing fields or JSON null mean unknown. Example messages for a UTC mirror without archives follow in topic order.

```json
{"online":true,"updated_at":"2026-12-18T04:00:00Z"}
```

`status`

```json
{
  "instance_id":"homelab","version":"0.1.0","uptime_seconds":7200,
  "updated_at":"2026-12-18T04:00:00Z","configuration_valid":true,"statistics_available":true,
  "health":"healthy","total_jobs":1,"enabled_jobs":1,"disabled_jobs":0,
  "running_jobs":0,"successful_jobs":1,"failed_jobs":0,"overdue_jobs":0,
  "last_execution":"2026-12-18T03:02:22Z","next_execution":"2026-12-19T03:00:00Z",
  "total_backup_size_bytes":null,"successful_executions":125,"failed_executions":1
}
```

`jobs/documents/state`

```json
{
  "updated_at":"2026-12-18T04:00:00Z","enabled":true,"status":"success","running":false,
  "overdue":false,"schedule":"0 3 * * *","next_execution":"2026-12-19T03:00:00Z",
  "last_status":"success","last_execution":"2026-12-18T03:02:22Z",
  "last_successful_execution":"2026-12-18T03:02:22Z","last_failed_execution":"2026-12-12T03:01:00Z",
  "last_duration_seconds":142,"last_backup_size_bytes":null,"last_transferred_bytes":1024,
  "last_transferred_files":2,"backup_count":null,"last_exit_code":0,"last_error":null,
  "total_executions":126,"successful_executions":125,"failed_executions":1
}
```

`storage/documents-mirror/state`

```json
{"updated_at":"2026-12-18T04:00:00Z","available":true,"capacity_bytes":10000000000,
 "free_bytes":3000000000,"used_bytes":7000000000,"usage_percent":70,
 "low_space":false,"backup_size_bytes":null}
```

## Sensor reference

One device per instance. The 44 definitions comprise 19 instance sensors, 18 per job and seven per local destination. Boolean fields use binary sensors. Other fields use sensors. Times are UTC strings, counts and measurements are integers. Cumulative execution counters use `total_increasing`. Home Assistant interprets a decrease as a counter reset. Other measurements use `measurement`. Technical fields such as version, heartbeat time and schedule are diagnostic.

### Instance

| Field | Meaning |
| --- | --- |
| `online` | Live heartbeat connectivity, independent of backup health |
| `health` | String, see priority below |
| `version`, `instance_id` | CLI application version and configured name, strings |
| `uptime_seconds`, `updated_at` | Service lifetime in seconds and status refresh time |
| `configuration_valid` | Boolean for the loaded snapshot. A rejected startup cannot publish. Editing the YAML does not change this snapshot. |
| `total_jobs`, `enabled_jobs`, `disabled_jobs` | Counts from the configuration |
| `running_jobs`, `successful_jobs`, `failed_jobs`, `overdue_jobs` | Enabled jobs running now, last completed successfully, last completed unsuccessfully, or overdue. Groups overlap. |
| `last_execution`, `next_execution` | Latest completion and earliest upcoming start among enabled jobs |
| `total_backup_size_bytes` | Sum of the latest verified tar.gz sizes when known for every enabled job. Each archive counts once, including temporary archives for SSH uploads. Mirror and plain rsync sizes are excluded. |
| `successful_executions`, `failed_executions` | Sum of job counters, including disabled jobs. Distinct from counts of latest outcomes. |

`statistics_available` is an additional protocol boolean. Health is `critical` for a failed, partial or interrupted result, an overdue job or an unavailable destination. Low space gives `warning`. Otherwise missing statistics, unavailable measurements of destination availability, uncertain deadlines or no enabled jobs give `unknown`. A job awaiting its first success gives `warning`. The remaining case is `healthy`. Only enabled jobs affect health.

### Job

| Field | Meaning |
| --- | --- |
| `enabled`, `running`, `overdue` | Configuration, active execution and missed deadline booleans |
| `status` | String, `disabled`, `running`, `never_run`, `success`, `partial`, `failed`, `interrupted` or `unknown` |
| `last_execution`, `last_successful_execution`, `last_failed_execution` | Most recent completion, full success and unsuccessful completion |
| `next_execution`, `schedule` | Next planned start and five-field cron string in the configured time zone |
| `last_duration_seconds` | Elapsed seconds for the last run |
| `last_backup_size_bytes` | Verified tar.gz size, including a temporary archive for SSH. Unknown if no archive was created. |
| `last_transferred_bytes`, `last_transferred_files` | Logical bytes and regular files transferred across completed source rsyncs. Excludes copies and protocol overhead. Unknown if sync fails or the footer is unreadable. |
| `backup_count` | Finalized primary archives matching retention rules. Unknown without an archive directory. |
| `last_exit_code`, `last_error` | Job exit code and first safe error code string. Recovery after abrupt termination has no known exit code. |
| `successful_executions`, `failed_executions` | Cumulative job counters |

The job JSON also includes `last_status` (last result or `never_run`, unchanged during a new run) and `total_executions` (sum of both counters).

### Storage

| Field | Meaning |
| --- | --- |
| `available` | Boolean for writable mount coverage, required mount, sentinel and destination checks. With `force`, an existing writable parent can qualify. |
| `capacity_bytes`, `free_bytes`, `used_bytes` | Filesystem capacity, available and used bytes from df. Reserved blocks can affect the sum. |
| `usage_percent` | Filesystem usage percentage reported by df |
| `low_space` | Boolean problem when available bytes fall below the configured MiB reserve or free inodes reach zero |
| `backup_size_bytes` | Logical lengths of matching finalized archives here. Unknown for mirrors or hard-linked archives. |

Storage sampling uses a five-second batch timeout, a one-minute cache and refreshes on job transitions. Filesystem readings can repeat for shared mounts. Never add them together. Only the top level of archive directories is inspected. No recursive usage estimate is attempted.

## Freshness and overdue jobs

Short-lived publishers cannot supply an instance Last Will. Treat the instance as offline on `online:false` (best effort at shutdown) or after three missed intervals. Discovery sets `expire_after` and uses the live heartbeat for availability. Retained snapshots alone cannot establish liveness. After network loss, a broker restart or a crash, check timestamps even if a dashboard still shows old values. Heartbeat loss can indicate a worker or network failure while backups continue.

The worker probes the installed Supercronic with harmless commands, using the configured time zone including DST, and caches the next times until due. An unreadable forecast gives unknown timing. The first observed scheduled start becomes a deadline in `deadlines.json`. It survives downtime. A full success at or after this time satisfies the obligation, including manual success. After **one hour of grace** without success the job is overdue, even if running. Long jobs can therefore alert. Further missed starts do not postpone the deadline. Disabled jobs have no deadline. New schedules, time zones or missing metadata start at the next observed occurrence. There is no reconstruction before first observation. Without writable metadata deadlines may be lost on restart.

## Statistics and removal

Schema 1 in `/data/statistics.json` is independent of the application version. It contains integer `schema_version`, UTC `created_at` and `updated_at`, `instance` with the three execution counters and `jobs` keyed by name with the counters and last-result fields above. Each completed job counts once. Partial and interrupted runs count as failures. Stale running reports are reconciled on startup under the job lock using recovery time. Skips, validation and previews do not count. A missing file starts fresh. Invalid files are preserved with numbered `.old` suffixes as needed. Failed writes can leave gaps. [Reset instructions](README.md#persistent-statistics).

Removed names are pruned on initialization or the next statistics update. A rename is a new job. Totals can decrease. Resetting statistics leaves ordinary reports and MQTT metadata in place.

Discovery publishes retained configurations at `<prefix>/<sensor or binary_sensor>/be_<instance>/<object>/config` on startup, after publication failure and hourly. IDs derive from the instance, scope and field. The worker keeps exact topics in `topics-<instance>.json` and clears obsolete definitions and state with empty retained payloads. To remove an installation, first disable monitoring and Discovery while keeping MQTT, the ID and the registry. Recreate the service and verify cleanup before stopping it. For Discovery alone disable just `homeassistant.enabled`.

If the old broker is offline, wait for reconnection. If MQTT or the installation is gone, the ID changed or the registry was deleted, use an authorized broker client to inspect the old namespaces. Clear **each verified old topic individually**, including any legacy reports you want to retire. Example using credentials in the Mosquitto client configuration:

```bash
mosquitto_pub -h mqtt.example.net -p 8883 --cafile /etc/ssl/certs/ca-certificates.crt \
  -q 1 -r -n -t homeassistant/sensor/be_homelab/job_documents_status/config
```

## Dashboards and alerts

Open **Settings → Dashboards**, create an empty dashboard and open it. Choose **Edit dashboard → ⋮ → Raw configuration editor**. Paste one complete file, replacing the empty dashboard configuration. These files contain `views`, not individual cards. No custom components or helpers are needed.

- [Minimal](examples/homeassistant/dashboard-minimal.yaml) shows instance health and timing. Replace `homelab`.
- [Detailed](examples/homeassistant/dashboard-detailed.yaml) adds a warning, job details, storage gauge and graphs. Replace `documents` with the job ID. Archive size is unknown for mirror-only backups. Gauge colors are visual thresholds, independent of the reserve.
- [Multi-instance](examples/homeassistant/dashboard-multi-instance.yaml) compares `homelab`, `asgard` and `munkanaplo-server`. Duplicate or remove a server card and its entries in the overview and both graphs. Last success and storage warnings refer to the example documents job on each server.

Check IDs in **Developer Tools → States** before pasting. Defaults use lowercase and underscores, e.g. `munkanaplo_server`. Renames and collisions can change them. Graphs need Recorder history.

Append the six list entries in [automations.yaml](examples/homeassistant/automations.yaml) to the file included by `automation: !include automations.yaml`. Alternatively paste one mapping without its leading list dash into **Settings → Automations & scenes → Create automation → Edit in YAML**. Replace `notify.mobile_app_my_phone` with your notification action, adjust IDs, check configuration and reload automations. Failure and overdue alerts follow state transitions. Low space and recovery require two stable minutes. Missing availability must last five minutes. The summary runs at 08:00 Home Assistant local time. Reloading resets pending delays.

If entities are missing, check scheduler logs, ACLs, TLS, the instance ID, prefix and retained configs. Subscribe with a separate reader and wait for a live heartbeat. For unknown statistics inspect permissions, disk space and `.old` files. For storage problems check the mounted destination and sentinel before changing the reserve.

[MQTT Discovery](https://www.home-assistant.io/integrations/mqtt/#mqtt-discovery) · [MQTT sensor](https://www.home-assistant.io/integrations/sensor.mqtt/) · [MQTT binary sensor](https://www.home-assistant.io/integrations/binary_sensor.mqtt/) · [Gauge](https://www.home-assistant.io/dashboards/gauge/) · [History graph](https://www.home-assistant.io/dashboards/history-graph/) · [Conditional](https://www.home-assistant.io/dashboards/conditional/) · [Automation YAML](https://www.home-assistant.io/docs/automation/yaml/)
