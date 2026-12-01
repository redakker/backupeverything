# Docker Backup

Docker Backup runs independent Linux backup jobs from one YAML file. Each job mirrors one or more files or directories with rsync. Jobs can also export databases, keep verified compressed archives, send copies to local disks or SSH servers, and report results over MQTT.

## Contents

- [Quick start](#quick-start)
- [How backups work](#how-backups-work)
- [Host filesystem and mounts](#host-filesystem-and-mounts)
- [Jobs and schedules](#jobs-and-schedules)
- [Practical examples](#practical-examples)
- [Database exports and consistency](#database-exports-and-consistency)
- [Archives, copies and retention](#archives-copies-and-retention)
- [Configuration reference](#configuration-reference)
- [CLI and daily operation](#cli-and-daily-operation)
- [Logs and container health](#logs-and-container-health)
- [MQTT monitoring](#mqtt-monitoring)
- [Home Assistant](#home-assistant)
- [Restoring backups](#restoring-backups)
- [Troubleshooting](#troubleshooting)
- [Security and limitations](#security-and-limitations)
- [Running directly on Linux](#running-directly-on-linux)
- [Development and testing](#development-and-testing)

## Quick start

### Installation

Use Docker Engine on Linux and a Docker Compose plugin that supports `bind.create_host_path`. Clone this repository, open its directory, and copy the minimal configuration.

```bash
cp examples/minimal/config.yaml config.yaml
```

### Configuration

In `config.yaml`, set the job's `sources`, `destination`, and `schedule`. Use existing source files or directories and write all data paths as absolute paths on the Docker host. The supplied job runs at minute 0 of each hour.

```yaml
logging:
  directory: /srv/docker-backup-demo/logs

jobs:
  - name: documents
    schedule: "0 * * * *"
    sources:
      - /srv/docker-backup-demo/source
    destination: /srv/docker-backup-demo/backups/documents
```

Adjust the corresponding binds in `docker-compose.yaml`. For example, a source at `/srv/photos` is mounted read-only at `/host/srv/photos`. Expose the local backup and log directories as writable binds. The supplied Compose file creates those directories on the host if they are missing and stores job state in a Docker-managed named volume. [Compose file](docker-compose.yaml) · [Mount policy](#host-filesystem-and-mounts)

### Starting the application

```bash
docker compose up -d --build
```

Compose builds the image and starts the service. The service validates `config.yaml` during startup. The build downloads pinned tools and needs access to Debian package mirrors and GitHub releases.

### Verifying the first backup

Wait for the first scheduled run or start one manually. Optional checks for the supplied `documents` job are below.

```bash
docker compose exec backup backup --validate
docker compose exec backup backup --job documents --dry-run
docker compose exec backup backup --job documents
docker compose exec backup backup --list-jobs
docker compose logs --tail=80 backup
```

Look for `status=success` in the job listing and compare a backed-up file with its source. With the default path layout, the source's full path appears beneath the job's destination.

### Optional demo setup

To try the supplied configuration and binds as written, prepare only the sample source before starting the service.

```bash
sudo install -d /srv/docker-backup-demo/source
printf 'Hello from the source\n' | sudo tee /srv/docker-backup-demo/source/hello.txt
```

After the first successful backup, compare the sample with its mirror. An exit code of zero means the files match.

```bash
sudo cmp /srv/docker-backup-demo/source/hello.txt \
  /srv/docker-backup-demo/backups/documents/srv/docker-backup-demo/source/hello.txt
```

### Advanced usage

The service defaults to UTC. Set `timezone` in YAML or copy the optional `.env.example` to `.env` and set `TZ`. Keep at least 1024 MiB free on the backup filesystem for the default reserve. See the [practical examples](#practical-examples) for archives, external and remote copies, databases, and monitoring.

<details>
<summary>Show the complete Compose file</summary>

```yaml
services:
  backup:
    build:
      context: .
    init: true
    restart: unless-stopped
    stop_grace_period: 2m
    environment:
      TZ: ${TZ:-UTC}
      HOST_ROOT: /host
    volumes:
      - type: bind
        source: /srv/docker-backup-demo/source
        target: /host/srv/docker-backup-demo/source
        read_only: true
        bind:
          create_host_path: false
      - type: bind
        source: /srv/docker-backup-demo/backups
        target: /host/srv/docker-backup-demo/backups
        bind:
          create_host_path: true
      - type: bind
        source: /srv/docker-backup-demo/logs
        target: /host/srv/docker-backup-demo/logs
        bind:
          create_host_path: true
      - type: bind
        source: ./config.yaml
        target: /app/config.yaml
        read_only: true
        bind:
          create_host_path: false
      - type: volume
        source: state
        target: /app/state
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

volumes:
  state:
```

</details>

## How backups work

1. Startup validates the YAML, takes a private configuration snapshot, generates and checks the crontab, and runs any startup jobs. Supercronic then runs in the foreground.
2. Each run locks its job and, by default, waits for the global lock. It opens a run log, records `running`, checks its primary destination, and runs any pre-commands.
3. Before synchronization the engine checks the destination again and checks all sources. Each source is synchronized to its own subtree or file. The default mirror keeps extra files.
4. With archives enabled, the engine compresses only the current job's mirrored source entries. It verifies the archive, finalizes it atomically, and attempts each copy independently.
5. Post-commands run after successful primary synchronization and, when enabled, successful primary archive creation. The engine applies retention to destinations that received a verified archive after post-commands pass. It records a final status and preserves the previous successful timestamp across failed or partial attempts.

Rsync uses size and modification time to decide whether regular files changed. It copies permissions and modification times, requests numeric IDs, and preserves symbolic links found inside source directories as links. Special files such as devices and sockets are skipped. Ownership preservation depends on the running user's privileges and destination filesystem. Hardlinks, ACLs, and extended attributes can be enabled separately. Hardlinks are preserved within an individual directory transfer. Source paths and mirror root paths must be real segments without symbolic links, including when a source is a single file.

### Mirror layout and exclusions

The sources `/srv/photos` and `/home/alex/notes` keep their parent directories under `/srv/backup/mixed`.

```text
/srv/backup/mixed/
├── home/alex/notes/
└── srv/photos/
```

Set `preserve_path: false` to place both basenames directly under the mirror root.

```text
/srv/backup/mixed/
├── notes/
└── photos/
```

Directory contents are synced under the basename in either mode, even when the configured path ends in a slash. A single file is copied to its corresponding explicit file path. Basename-only mode rejects duplicate basenames in one job. Leave old mirror contents until you have verified any change in layout or configured sources. Removing a source from the configuration leaves its old subtree in place.

`exclude` uses rsync patterns within each directory source. For example, `".git/"` applies anywhere, `"/cache/***"` selects the source-root cache subtree, and `"*.tmp"` matches temporary names. An explicitly configured file source is always selected. Existing excluded entries are protected from deletion by default. Archives represent the resulting mirror under the current job's selected paths, so old or excluded files already in those mirrored subtrees may still appear.

With `sync.delete: false`, deleting a file from the source leaves its copy on the next run. With `sync.delete: true`, rsync deletes it from the corresponding directory subtree only. Unrelated mirror siblings are outside that deletion scope. Inspect a dry run for `*deleting` lines before enabling deletion on an existing mirror. A missing required source stops the run before synchronization starts. Rsync exit 0 means the transfer succeeded. Every nonzero exit is a failure, including 23 for partial transfer and 24 for vanished source files. A live filesystem can change during a run. File-level updates or completed deletions can survive a failed mirror update.

## Host filesystem and mounts

Put **original host paths** in YAML. A host path of `/srv/photos` typically has `source: /srv/photos` and `target: /host/srv/photos` in Compose. `HOST_ROOT=/host` gives the engine its single translation prefix, so the YAML continues to say `/srv/photos`. State and configuration themselves use process paths such as `/app/state` and `/app/config.yaml`.

Use selective binds for normal operation. To add a source, point a read-only bind at the existing host file or directory and add its original path to `sources`. To add a destination, expose a dedicated job directory or its parent as a writable bind. Compose can create an ordinary local output directory during startup. The engine checks mount coverage and writability before creating any backup data.

| Bind path | `bind.create_host_path` | What to prepare |
| --- | --- | --- |
| Ordinary local backup, log, archive, or secondary copy directory | `true` | Choose its absolute host path. Compose creates the directory if needed. |
| Local application state directory, if using a bind | `true` | Bind it to `/app/state`. The backup user must own the directory and be able to write to it. The supplied files use a named volume instead. |
| Backup source file or directory, `config.yaml`, SSH material, or secret | `false` | Ensure the actual file or directory exists and bind it read-only. |
| External drive, network filesystem, or destination requiring mount identity checks | `false` | Mount the filesystem and prepare the bind path and configured sentinel before startup. |

Keep `create_host_path: false` on sources so a typo fails at startup instead of presenting an empty source to rsync. Use the same setting on external or network paths so a missing mountpoint cannot become an ordinary host directory. The long bind syntax makes the creation policy explicit. [Docker bind mounts](https://docs.docker.com/engine/storage/bind-mounts/)

Recreate the service with `docker compose up -d --force-recreate backup` after changing mounts, environment, or secrets. Restart the service for YAML changes written to the existing bind-mounted file. Editors that replace `config.yaml` atomically can leave the old bind pointing to the previous inode, in which case recreate the service too.

<details>
<summary>Full host root alternative</summary>

Replace the selective data and log binds with the host root and writable exceptions. Keep the configuration and state mounts from the original Compose file. The data paths in YAML stay identical.

```yaml
volumes:
  - type: bind
    source: /
    target: /host
    read_only: true
    bind:
      create_host_path: false
  - type: bind
    source: /srv/docker-backup-demo/backups
    target: /host/srv/docker-backup-demo/backups
    bind:
      create_host_path: true
  - type: bind
    source: /srv/docker-backup-demo/logs
    target: /host/srv/docker-backup-demo/logs
    bind:
      create_host_path: true
```

This mode exposes most of the host filesystem to the process and its configured hooks. Mount identity and permissions still apply to the selected paths. Use a narrower set of read-only binds when possible.

</details>

### External filesystems

A Docker bind can point at an ordinary directory on the system disk even if an external drive or network share was expected there. Keep `bind.create_host_path: false` for these mounts and for any bind that depends on their identity. Confirm the filesystem is mounted on the host, then place a unique marker such as `/mnt/backup-ssd/.docker-backup-drive` on that filesystem. Set `required_mount` and `sentinel` on each source, mirror, archive, or local copy that relies on it. In Docker, the engine requires the exact mountpoint to be exposed and the sentinel to match on the same visible mount. Native Linux can verify an exact mountpoint without a sentinel. A sentinel by itself is also supported and must be on the mount covering the data path. [External drive example](examples/external-drive/README.md)

Default Docker bind propagation is private. A host filesystem mounted or remounted after container startup can leave the existing container bound to the old mount or to the directory underneath. Confirm the filesystem on the host with `findmnt --mountpoint /mnt/backup-ssd` and recreate the container. A marker proves the identity of the filesystem visible in the container. The host can still have moved to a different mount since creation. The engine rejects nested mounts inside a transfer tree and same-filesystem bind aliases that cause paths to overlap. Pick narrower roots for source trees with nested mounts.

## Jobs and schedules

Every job supplies one standard five-field cron expression. The fields are minute, hour, day of month, month, and day of week. Use separate jobs for independent frequencies and separate destinations for each job.

| Expression | Schedule |
| --- | --- |
| `*/5 * * * *` | Every five minutes |
| `*/30 * * * *` | At minute 0 and 30 |
| `0 * * * *` | At the top of each hour |
| `0 */2 * * *` | Every two hours on the hour |
| `0 3 * * *` | Daily at 03:00 |
| `0 4 * * 0` | Sunday at 04:00 |
| `0 3 1 * *` | First of the month at 03:00 |

Change a frequency by editing that job's `schedule`, validating the file, and restarting or recreating the service. Disabled jobs are omitted from the crontab, startup jobs, and `--all`. `run_on_startup: true` explicitly runs the enabled job once before Supercronic starts, on every restart. Missed schedules are left missed. Supercronic uses the same timezone as logs, state, and MQTT timestamps. Local times during daylight saving transitions can be skipped or ambiguous. Use UTC for schedules that must avoid those transitions.

The per-job lock is taken before the general execution lock. A second invocation of a running or queued job is skipped. Different jobs wait for each other by default. `scheduler.parallel_jobs: true` lets independent jobs from separate invocations run concurrently. `--all` and startup run jobs one at a time in listed order. Locks use a private persistent state directory and release when the last process holding the descriptor exits. The supported scope is one backup instance with its own destinations and state. Give separately deployed instances separate directories, state volumes, and MQTT topics.

Supercronic waits for active jobs at shutdown. Set `stop_grace_period` to fit your workload. A direct SIGTERM or SIGINT received by a job stops its managed operation and records interruption when possible. A forced container stop can leave an incomplete mirror or a partial file. On restart, a `running` record with a free job lock is recovered as `failed` with `JOB_INTERRUPTED`.

## Practical examples

Each directory contains a complete Compose file, config, environment example, and operating instructions. Use the sample source paths for a demo or point both YAML files at existing sources. Compose creates the ordinary local backup, archive, and log directories in these examples. Set up the listed external resources, credentials, and source binds before starting an advanced example.

| Example | What it demonstrates |
| --- | --- |
| [Simple directory](examples/minimal/README.md) | Hourly local backup and manual verification |
| [Multiple sources](examples/multiple-sources/README.md) | Two source roots and both path layouts |
| [Independent jobs](examples/multiple-jobs/README.md) | Documents every 30 minutes, application every two hours, system settings weekly |
| [Exclusions and deletion](examples/exclusions/README.md) | Source-root patterns and dry-run deletion output |
| [Compressed archives](examples/archives/README.md) | Daily tar.gz with five retained archives |
| [External drive](examples/external-drive/README.md) | Exact mount and sentinel verification, independent retention |
| [Remote SSH](examples/remote-backup/README.md) | A dedicated key, verified host identity, remote retention |
| [Databases](examples/databases/README.md) | MariaDB, MySQL, PostgreSQL, and SQLite exports |
| [MQTT](examples/mqtt/README.md) | Optional broker authentication and status |
| [Home Assistant](examples/home-assistant/README.md) | Sensors, failure notifications, and an overdue check |
| [Homelab](examples/homelab/README.md) | Multiple schedules, hooks, mirrors, archives, drive and SSH copies, and TLS MQTT |

## Database exports and consistency

Hooks run in order inside the backup process environment using `bash -c`. They may call a client already installed in an application container using `docker exec`. For database exports, write a temporary file in the final dump's directory and rename it only if the dump succeeds. Bind that directory read-write into the exporting container and read-only into the backup container, so the engine can recheck and copy the final file. A container-internal path or Docker-managed volume is visible to the backup process only if explicitly exposed.

Keep the connection details in a private client option file, `.pgpass`, an existing local authentication mechanism, or a secret store. A relational database requires a consistent export strategy for the data being backed up. MariaDB/MySQL `--single-transaction` suits transactional tables when concurrent schema changes are avoided. Coordinate writes to nontransactional tables. `pg_dump` exports one PostgreSQL database. Capture roles and tablespaces separately with `pg_dumpall --globals-only` if they are needed. SQLite's CLI can dump or back up a database through its connection. Copying active database files can capture data and journals from different points in time.

A pre-command normally stops the job on failure. `continue_on_error: true` permits subsequent commands, records the error, and yields at best a partial result. A failed post-command yields a failed run and suppresses retention for that run. Its `continue_on_error` option permits later post-commands. Initial timeout is 300 seconds per command. Hooks receive empty stdin and can supply their own input with redirects or heredocs. When a job is interrupted, local hook processes are signaled. Commands launched through Docker or another remote service can outlive their local client, so design exports to tolerate retries. Hook text is excluded from logs and redacted in dry runs. Hook output goes directly to the run log and container logs. Avoid printing secrets or enabling shell tracing.

## Archives, copies and retention

An enabled archive comes from the synchronized mirror. Members use relative original path names or the configured basename layout. An archive such as `documents_2026-11-29_03-00-00_1795917600000000000_6ec7d9a21528.tar.gz` uses local wall time, epoch nanoseconds, and a random suffix. The engine writes a private `.partial` file beside the final archive, checks the gzip stream and tar structure, then renames it. Size and duration are logged and reported. The default archive location is `<destination>.archives/<job-name>`.

Local copies verify the bytes before final rename. SSH copies require a pre-existing, writable remote directory, strict host key verification, public key authentication, rsync, Bash, and GNU coreutils on the server. Use an SSH alias for a custom port or address. Remote paths are absolute and restricted to letters, digits, dot, underscore, hyphen and slash. The engine checks remote free space and inodes with GNU `df`, uploads to a distinct temporary path, and confirms the SHA-256 digest before final rename. A remote filesystem that cannot report free bytes reliably fails the preflight. A connection error or failed transfer leaves prior completed copies available. Forced shutdown or an unreachable server during cleanup can leave temporary files for inspection.

Each archive directory or copy keeps the newest `retention_count` completed files for that job. Defaults are five at each location, and zero keeps all completed archives. A location is pruned only after a new archive has been verified there and required post-commands have passed. Other jobs' files, temporary files, symlinks, and names outside the engine's exact filename format are ignored. Retention uses the embedded epoch timestamp for ordering across local timezone changes. Archive history can include a verified primary archive from a run whose copy or post-command later failed. Mirrors keep the latest copied tree and provide no version retention.

Before any transfer the engine checks mounts and free space, including inodes when the filesystem reports them. `min_free_space_mb` uses MiB. Copy preflight requires space for both the reserve and the completed archive bytes. For mirrors and compression the free-space check is a starting threshold. Changed file sizes, compression ratios, quotas, and concurrent writers can still cause an out-of-space failure. Existing history is preserved during space failures. A copy failure is independent of other copies and yields a partial run if the primary operations succeed.

## Configuration reference

Use one YAML document. Unknown fields, duplicate keys, invalid types, overlapping write paths, and unsafe source-to-destination combinations are rejected. Job names and project names are case-sensitive. Use the [annotated config.example.yaml](config.example.yaml) for a full worked schema.

### Global settings

| Field | Type and default | Rules and example |
| --- | --- | --- |
| `name` | String, `docker-backup` | Project label for status and the default MQTT topic. Example `homelab`. |
| `timezone` | String, process `TZ` or `UTC` | IANA timezone from system tzdata. Example `Europe/Budapest`. |
| `scheduler.parallel_jobs` | Boolean, `false` | Allow concurrent independent jobs. Example `true`. |
| `logging.directory` | Absolute host path, `/var/log/backup` | Writable and separate from backup data. Example `/srv/backup-logs`. |
| `logging.retention_days` | Integer 0–36500, `10` | Age in 24-hour days. Zero disables cleanup. Example `14`. |
| `logging.level` | String, `info` | `debug`, `info`, `warn`, or `error`, case-insensitive. Command output is captured at every level. |
| `defaults` | Mapping, optional | Contains any inheritable job options below. Nested objects deep-merge. Explicit lists replace the inherited list including with `[]`. |
| `jobs` | Nonempty list, required | One mapping per named job. |

### Job and source fields

| Field | Type and default | Rules and example |
| --- | --- | --- |
| `name` | String, required in job | 1–63 ASCII letters, digits, underscores or hyphens, beginning with a letter or digit. Unique. Example `documents`. |
| `schedule` | String, required in job | Standard five fields. Quote in YAML. Example `"0 3 * * *"`. |
| `sources` | Nonempty list, required in job | Absolute strings or mappings with required `path` plus optional mount verification. Example `[/srv/photos, /srv/export.sql]`. |
| `destination` | Absolute host path, required in job | Dedicated writable mirror root. Example `/srv/backup/photos`. |
| `enabled` | Boolean, `true` | Inherited. Set `false` to disable. |
| `preserve_path` | Boolean, `true` | Inherited. Set `false` for basename layout. |
| `run_on_startup` | Boolean, `false` | Inherited. Set `true` for an initial run on every startup. |
| `exclude` | List of strings, `[]` | Inherited and replaced as a list. Example `[".git/", "*.tmp"]`. |
| `pre_commands`, `post_commands` | Lists, `[]` | Inherited and replaced as lists. Strings or mappings with a required nonempty `command`, integer `timeout_seconds` 1–86400 (default 300), and Boolean `continue_on_error` (default false). Example `[{command: "docker exec app export-data", timeout_seconds: 900}]`. |
| `required_mount`, `sentinel` | Optional path and mapping | Inherited for the primary destination. Also accepted individually on source objects, archives and local copies. See below. |
| `sync`, `archive` | Mappings, optional | Deep-merged with inherited settings. |
| `copies` | List, `[]` | Inherited and replaced as a list. Requires an enabled archive when nonempty. |

### Synchronization, archive and copy fields

| Field | Type and default | Rules and example |
| --- | --- | --- |
| `sync.delete` | Boolean, `false` | Enable scoped deletion under each directory mirror. |
| `sync.min_free_space_mb` | Integer 0–1000000000, `1024` | Minimum starting free MiB. Zero leaves the inode check in place. Example `2048`. |
| `sync.hardlinks`, `sync.acls`, `sync.xattrs` | Booleans, `false` | Enable rsync `-H`, `-A`, or `-X`. Example `acls: true`. ACL and xattr settings also apply to archive creation. |
| `archive.enabled` | Boolean, `false` | Enable archive creation from the mirror. |
| `archive.directory` | Absolute host path, derived | Defaults to `<destination>.archives/<job-name>`. Example `/srv/archives/photos`. Keep it outside the mirror and source roots. |
| `archive.format` | String, `tar.gz` | GNU tar and gzip. |
| `archive.retention_count` | Integer 0–100000, `5` | Keep this many completed archives, or all if zero. |
| `archive.min_free_space_mb` | Integer 0–1000000000, effective sync reserve | Example `4096`. |
| `copies[].name` | String, required per copy | Same syntax as job names. Unique within the job. Example `offsite`. |
| `copies[].destination` | String, required per copy | Absolute host directory or `user@host:/absolute/path`. Example `backup@vault:/srv/archives/photos`. |
| `copies[].retention_count` | Integer 0–100000, `5` | Independent of archive retention. Example `14`. |
| `copies[].min_free_space_mb` | Integer 0–1000000000, effective sync reserve | Required free MiB in addition to the size of the new archive. Example `1024`. |
| `copies[].connect_timeout_seconds` | Integer 1–300, `10` | SSH only. Timeout for establishing a connection. |
| `copies[].transfer_timeout_seconds` | Integer 1–86400, `3600` | SSH only. Applies separately to transfer, remote preflight, verification, and retention. |
| `required_mount` | Absolute host path, unset | Exact mountpoint containing the configured source or destination. Example `/mnt/backup-ssd`. In mapped mode use a sentinel with it. |
| `sentinel.path`, `sentinel.value` | Absolute host file and nonempty string, both required when sentinel is set | Must be on the same mount and outside writable backup directories. The regular file must match, with an optional final newline. Example `{path: /mnt/backup-ssd/.volume-id, value: ssd-01}`. |

Local data paths are absolute, reject dot segments, and support spaces. The engine normalizes repeated and trailing slashes. The filesystem root is unavailable as a data path. Write roots must be disjoint even for disabled jobs. Sources can be shared across jobs when neither job writes over them.

### MQTT fields

| Field | Type and default | Rules and example |
| --- | --- | --- |
| `mqtt.enabled` | Boolean, `false` | Enable the publisher. |
| `mqtt.host` | String, required if enabled | Broker DNS name or IP. Example `mqtt.example.net`. |
| `mqtt.port` | Integer 1–65535, `1883` or TLS `8883` | Port 8883 requires TLS enabled. |
| `mqtt.topic` | String, `/backup/<name>` | Nonempty base topic without wildcards or a trailing slash. Example `backup/homelab`. |
| `mqtt.retain` | Boolean, `true` | Retain latest job and aggregate reports on the broker. |
| `mqtt.qos` | Integer 0–2, `1` | MQTT publication QoS. |
| `mqtt.username_env`, `mqtt.password_env` | Environment variable names, unset | Example `BACKUP_MQTT_USERNAME`. A password requires a username. |
| `mqtt.username_file`, `mqtt.password_file` | Absolute host paths, unset | Alternatives to the corresponding environment variables. Use private single-line files on read-only mounts. |
| `mqtt.timeout_seconds` | Integer 1–60, `5` | Timeout per publish attempt. |
| `mqtt.attempts` | Integer 1–5, `2` | Maximum attempts per retained report. |
| `mqtt.tls.enabled` | Boolean, `false` | Verify broker identity and encrypt traffic with TLS. |
| `mqtt.tls.ca_file` | Absolute host path, unset | Optional PEM trust bundle with TLS enabled. Defaults to the system trust store. |

### Environment variables

| Variable | Default | Purpose |
| --- | --- | --- |
| `HOST_ROOT` | `/host` | Canonical container prefix for host paths. Set to empty for direct Linux operation. |
| `BACKUP_CONFIG` | `/app/config.yaml` | Configuration file as seen by the process. CLI `--config` overrides it. |
| `BACKUP_STATE_DIR` | `/app/state` | Persistent process path for locks and reports. The owner must be the backup user. |
| `BACKUP_RUN_DIR` | `/app/run` | Private process path for the validated snapshot, crontab, PID and scheduler lock. |
| `TZ` | `UTC` if missing | Timezone fallback when YAML omits `timezone`. |
| Names specified by `mqtt.*_env` | Unset | Single-line broker credentials. Compose examples use `BACKUP_MQTT_USERNAME` and `BACKUP_MQTT_PASSWORD`. |

User-defined hooks also inherit the process environment. Restrict its contents to variables needed by the service and its hooks.

## CLI and daily operation

```bash
docker compose up -d
docker compose down
docker compose restart backup
docker compose logs -f backup
docker compose exec backup backup --validate
docker compose exec backup backup --list-jobs
docker compose exec backup backup --job documents
docker compose exec backup backup --all
docker compose exec backup backup --job documents --dry-run
docker compose exec backup backup --all --dry-run
docker compose exec backup backup --config /app/config.yaml --validate
docker compose run --rm backup backup --all
```

Use `backup --help` and `backup --version` for CLI details. `--validate` reads the YAML file and checks schema and schedules. Mounts, live source availability and free space are checked during a run or dry run. Use `docker compose exec` on a running service so manual runs and listings use its validated snapshot. With the scheduler stopped, `docker compose run --rm` starts a fresh container and loads the YAML directly. `--all` runs enabled jobs in order and continues after errors.

| Code | Meaning |
| --- | --- |
| 0 | All attempted operations succeeded or there were zero enabled jobs in `--all`. |
| 1 | Required operation failed. |
| 2 | Invalid configuration, argument, dependency or runtime setup. |
| 3 | Primary backup completed with a continued pre-command error, copy error, or retention error. |
| 4 | Manual invocation skipped because a job was disabled, running or queued. |
| 130 / 143 | Direct interruption by SIGINT / SIGTERM. |

`--all` prioritizes 1, then 2, then 3, then 4. Scheduled duplicates are logged and exit zero to avoid a scheduler error for an intentional skip. Dry runs use rsync's native dry run when the destination parent exists. They show validated paths and redacted effective config, itemized changes, planned archives, copy destinations, and local retention candidates. Hooks, MQTT, and normal run logs and state updates are bypassed. If a parent is absent or a skipped pre-command normally generates the source, estimates can be incomplete. Remote checks and retention are deferred. Dry runs use no execution lock and may observe a mirror while a real run changes it.

For a fresh deployment or a rebuild after updating the checkout, run `docker compose up -d --build`. Startup validates the configuration. Use the manual commands above to inspect a run or diagnose a problem. Keep the same Compose project, named state volume, and host binds when recreating the container. `docker compose down` keeps the named state volume. Adding `-v` removes it and its job history. Backups and logs in host binds survive container removal and recreation.

## Logs and container health

Each run writes a private `<job>_<run-id>.log` in `logging.directory` and sends events and command output to the container logging driver. Logs include local time with offset, severity, job, operation, and error code where applicable. Log cleanup runs daily at midnight independently of backups. It uses file modification time and skips active locked logs, symlinks, and filenames outside the service's run format. Compose rotates its own JSON logs at 10 MB with three files separately from application cleanup.

The healthcheck verifies the scheduler process, its configuration snapshot and crontab, and state directories. Use `docker compose ps` to see container health and `docker compose exec backup backup --list-jobs` to see backup outcomes. An initialized scheduler remains healthy when a job fails.

## MQTT monitoring

Use a broker already reachable from the container. An example configuration fragment follows. Add these keys to a complete backup configuration.

```yaml
mqtt:
  enabled: true
  host: mqtt.example.net
  topic: backup/demo
  username_env: BACKUP_MQTT_USERNAME
  password_env: BACKUP_MQTT_PASSWORD
  qos: 1
  retain: true
  tls:
    enabled: true
```

Set the environment values in the Compose example's private `.env` file, or bind single-line secret files and choose the matching `*_file` fields instead. Configure the broker to allow the account to publish to the selected prefix. TLS validates the broker's certificate using the image's root CAs unless you configure `ca_file`. A TLS connection defaults to port 8883. Set a different port explicitly if needed. The service uses private temporary Mosquitto client configuration files to keep credentials out of its publish command arguments.

| Topic | Contents |
| --- | --- |
| `backup/demo/jobs/documents` | Latest running or final report for the documents job. |
| `backup/demo/status` | Combined latest known reports for all enabled jobs. |
| `backup/demo/events/documents` | Non-retained `skipped` notifications for duplicate invocations. |

A partial run with an unavailable external drive produces a job payload like this one.

```json
{
  "name": "monitoring",
  "job": "documents",
  "status": "partial",
  "started_at": "2026-11-29T03:00:00+01:00",
  "finished_at": "2026-11-29T03:04:32+01:00",
  "last_success_at": "2026-11-28T03:03:50+01:00",
  "duration_seconds": 272,
  "archive_size_bytes": 2587713536,
  "archive_duration_seconds": 81,
  "free_space_bytes": 152471339008,
  "errors": [
    {"code": "MOUNT_NOT_AVAILABLE", "stage": "copies/external", "message": "Required mount is unavailable"}
  ],
  "copies": [{"name": "external", "status": "failed"}]
}
```

The status values are `running` after locks and logging initialize, `success` after every required operation succeeds, `partial` after a successful primary backup with a continued pre-command, copy or retention error, and `failed` when a required operation fails. `skipped` reports a duplicate attempt on its event topic and leaves the retained job status intact. Explicitly invoking a disabled job produces a CLI skip. Copy entries report `success`, `failed`, or `retention_failed`. Missing metrics use JSON null. Free space measures the primary filesystem at preflight. Archive duration measures archive preparation and verification. Only complete success advances `last_success_at`.

The aggregate is `running` if any job is running, otherwise `failed` if any latest run failed, `partial` if any was partial, and `success` if all enabled jobs have succeeded. Other service states are `pending`. Jobs with no record appear as `never_run`. Status and the last successful timestamp are persisted in the state volume. Reports reflect job outcomes and can be stale if the broker was offline or the container was interrupted. The publisher opens short-lived sessions and supplies no online or Last Will topic.

Inspect retained messages using `mosquitto_sub` from an authorized client. This example uses a private Mosquitto client options file at the normal configuration location for clients v2.0 and up.

```bash
client_dir=$(mktemp -d)
read -r -p 'Broker hostname: ' broker
read -r -p 'MQTT user: ' mqtt_user
read -r -s -p 'MQTT password: ' mqtt_password
printf '\n'
(umask 077; printf '%s %s\n' '-u' "$mqtt_user" '-P' "$mqtt_password" > "$client_dir/mosquitto_sub")
unset mqtt_password
XDG_CONFIG_HOME="$client_dir" mosquitto_sub -h "$broker" -p 8883 \
  --cafile /etc/ssl/certs/ca-certificates.crt -q 1 -v -t 'backup/demo/#' -W 10
rm -- "$client_dir/mosquitto_sub"
rmdir -- "$client_dir"
```

For a plaintext test broker, use port 1883 and omit the CA option. Publish failures use bounded retries and appear as warnings; backup data operations and state updates continue. Error codes in job payloads are `SOURCE_NOT_FOUND`, `SOURCE_NOT_MOUNTED`, `DESTINATION_NOT_WRITABLE`, `DESTINATION_NOT_MOUNTED`, `MOUNT_NOT_AVAILABLE`, `INSUFFICIENT_SPACE`, `PRE_COMMAND_FAILED`, `POST_COMMAND_FAILED`, `COMMAND_TIMEOUT`, `RSYNC_FAILED`, `ARCHIVE_FAILED`, `ARCHIVE_VERIFICATION_FAILED`, `COPY_FAILED`, `REMOTE_UNREACHABLE`, `RETENTION_FAILED`, `JOB_INTERRUPTED`, and `INTERNAL_ERROR`. Duplicate events use `JOB_ALREADY_RUNNING`. Invalid startup configuration returns `CONFIG_INVALID` on stderr before a trusted broker configuration exists.

## Home Assistant

Connect Home Assistant's MQTT integration to the same broker, then merge the [sensor and automation example](examples/home-assistant/home-assistant.yaml) as described in the [deployment example](examples/home-assistant/README.md). If your current config includes an automation file, append the automation list entries there. Match topics to the project's `mqtt.topic` and check entity IDs in **Developer Tools → States**. [Home Assistant MQTT setup](https://www.home-assistant.io/integrations/mqtt/) · [MQTT sensor configuration](https://www.home-assistant.io/integrations/sensor.mqtt/)

The example shows the job status, last success, last execution, duration, archive size, free space, errors, and aggregate. It raises a notification for failed and partial runs with tailored messages for space, mount and SSH errors. A separate check flags a daily job after 26 hours without a complete success. Adjust that interval to your schedule and recovery window, and repeat the sensors and automation definitions for other jobs as needed. [Home Assistant MQTT trigger data](https://www.home-assistant.io/docs/automation/trigger-data/)

## Restoring backups

Create a separate restore directory, compare the restored data and permissions, then decide when to put it back in service. Restoring to a live path can overwrite existing files. Stop or quiesce the relevant application as appropriate before switching data. Use the reduced privileges appropriate for inspection and obtain the required identity and filesystem permissions for a final restore.

### Mirror

These commands restore one file and then an entire directory from the optional quick-start demo.

```bash
restore_dir=$(mktemp -d)
mirror=/srv/docker-backup-demo/backups/documents/srv/docker-backup-demo/source
mkdir -p "$restore_dir/file" "$restore_dir/tree"
sudo cp --preserve=timestamps -- "$mirror/hello.txt" "$restore_dir/file/"
sudo rsync -a --numeric-ids -- "$mirror/" "$restore_dir/tree/"
sudo cmp -- "$restore_dir/file/hello.txt" "$restore_dir/tree/hello.txt"
```

With basename layout, a single directory source appears at `<destination>/<basename>`. For production restores add the appropriate rsync ACL, xattr, and hardlink flags if these were preserved by the backup job.

### Local or remote archive

List available archives and choose an exact file. For remote copies, run the following from the `remote-backup` example directory after setting up the SSH alias. Paste a full path returned by the first command.

```bash
docker compose run --rm backup ssh -o BatchMode=yes -o StrictHostKeyChecking=yes \
  backup@backup-server 'find /srv/docker-backup/remote -maxdepth 1 -name "documents_*.tar.gz" -print'
read -r -p 'Remote archive path: ' remote_archive
remote_restore=$(mktemp -d)
docker compose run --rm -T -v "$remote_restore:/restore" backup \
  scp -o BatchMode=yes -o StrictHostKeyChecking=yes "backup@backup-server:$remote_archive" /restore/
printf 'Downloaded archive: %s/%s\n' "$remote_restore" "${remote_archive##*/}"
```

For either an on-disk archive or the downloaded copy, run the following. Choose a relative member exactly as listed, without a leading slash. The final extraction builds the entire archive's relative tree in a separate directory.

```bash
read -r -p 'Local archive path: ' archive
sudo gzip -t -- "$archive"
sudo tar -tzf "$archive"
read -r -p 'One member to extract: ' member
restore_dir=$(mktemp -d)
mkdir -p "$restore_dir/file" "$restore_dir/tree"
sudo cat -- "$archive" | tar -xz --no-same-owner -C "$restore_dir/file" -- "$member"
sudo cat -- "$archive" | tar -xz --no-same-owner -C "$restore_dir/tree"
find "$restore_dir" -type f
```

Use a private empty directory. Inspect symbolic links before opening restored content. The checks verify compression and archive structure. Verify content against an independent known-good checksum or an application restore when possible. Ownership and ACL restoration require appropriate permissions and a filesystem that supports them.

### SQL dump

Select a compatible database version and a disposable or empty target. Imports run the SQL in the dump and can replace existing objects and data, especially with an all-databases export. For MariaDB or MySQL, prepare a privileged restore client option file at `/run/secrets/restore.cnf` in the restore container. PostgreSQL requires a target database and any referenced roles, extensions, and tablespaces. Set authentication in the restore environment rather than passing a password in the command. Use the applicable command below after choosing the restored dump file.

```bash
read -r -p 'Restored backup.sql path: ' dump
read -r -p 'Target restore container (MariaDB/MySQL/PostgreSQL): ' target
# MariaDB
docker exec -i "$target" mariadb --defaults-extra-file=/run/secrets/restore.cnf < "$dump"
# MySQL
docker exec -i "$target" mysql --defaults-extra-file=/run/secrets/restore.cnf < "$dump"
# PostgreSQL, in a container configured with these connection variables
docker exec -i --user postgres "$target" sh -eu -c \
  'user=${POSTGRES_USER:-postgres}; exec psql --no-password -v ON_ERROR_STOP=1 -U "$user" --dbname "${POSTGRES_DB:-$user}"' < "$dump"
```

For SQLite, restore into a new file.

```bash
read -r -p 'Restored SQLite backup.sql path: ' dump
restore_dir=$(mktemp -d)
sqlite3 -batch -bail "$restore_dir/application.db" < "$dump"
sqlite3 "$restore_dir/application.db" 'PRAGMA integrity_check;'
```

Check tables, record counts, and application behavior in the restored environment. An application-level restore test is the evidence that the dump is usable.

## Troubleshooting

Start with `docker compose ps`, `docker compose logs --tail=100 backup`, and `docker compose exec backup backup --list-jobs`. When the service is stopped, use `docker compose run --rm backup backup --validate`.

| Symptom or code | Diagnosis and action |
| --- | --- |
| Container fails to start | Read the output from `docker compose up -d --build`. For a missing bind, check the exact host path for the source, config file, credentials, or mounted filesystem. For local output paths, check that the daemon can create and mount the directory. Use `docker compose logs backup` and optional `backup --validate` to diagnose `CONFIG_INVALID`. |
| Invalid cron or job absent | Inspect the job's `schedule` and enabled flag with `--list-jobs`. Quotes and five fields are required for ordinary YAML cron strings. Check the timezone and restart after validation. The active crontab is at `/app/run/crontab`. |
| `SOURCE_NOT_FOUND` | Check the original file with `ls -ld` and check the matching path inside the container with `docker compose exec backup ls -ld /host/srv/docker-backup-demo/source`. If a hook generates a dump, inspect its exit and output. |
| `SOURCE_NOT_MOUNTED` or `DESTINATION_NOT_MOUNTED` | Inspect coverage with `docker compose exec backup findmnt -T /host/srv/docker-backup-demo` or the specific available path. Check Compose bind targets, `HOST_ROOT`, and any symlink in the path. Recreate after fixing binds. |
| `DESTINATION_NOT_WRITABLE` | Check `findmnt` mount options, user identity, and directory ownership on the host. A mirror directory also rejects a path whose type disagrees with its source. Prepare an appropriate writable path before retrying. |
| `MOUNT_NOT_AVAILABLE` | Confirm the external drive via host `findmnt --mountpoint /mnt/backup-ssd`, verify the marker contents and exposed mount, and recreate after remount. A nested mount error requires narrower nonoverlapping paths. |
| `INSUFFICIENT_SPACE` | On the target run `df -h` and `df -i`. Increase space, choose a larger filesystem, or change the configured reserve deliberately. Earlier archives remain available. |
| `RSYNC_FAILED` | Read the transfer's exit and itemized output in the job log. Check filesystem permissions, feature support, and live changes at the source. Exit 23 and 24 require investigation and a fresh run. |
| Unexpected directory tree | Compare `sources`, `destination`, and `preserve_path` with the [mirror layout](#mirror-layout-and-exclusions). Use dry-run output and validate the new layout before removing old files. |
| `ARCHIVE_FAILED` or `ARCHIVE_VERIFICATION_FAILED` | Inspect GNU tar or gzip output, disk space, and the archive directory. Check existing completed archives using `gzip -t` and `tar -tzf`. |
| SSH authentication or host key error | Run the strict SSH connection test in the [remote example](examples/remote-backup/README.md). Check that the key belongs to the dedicated user, the private key is mode 0600, and the verified server key matches the alias. |
| `REMOTE_UNREACHABLE` or `COPY_FAILED` | Confirm DNS, port, firewall, remote dependencies, permissions, and free space. Look for an SSH exit 255 or timeout, or transfer/verification output. An SSH copy's local primary archive remains available. |
| Database hook error or timeout | Run the same command inside its application container. Check credentials, destination permissions, command availability, timeout and that the previous dump is usable. |
| Docker socket unavailable | For Docker-based hooks, check `docker compose exec backup docker version` and the optional socket bind and user access. File-only jobs use normal filesystem access. |
| MQTT authentication or broker failure | Subscribe with a test account from the same network. Confirm broker address, CA, username, credential source, topic ACL and port. The job log warns on publish failure. |
| Home Assistant sensor missing or stale | Use Developer Tools to check entity IDs and listen for the full topic. Verify MQTT integration setup, topic prefix, broker retention, and latest successful job time. |
| `JOB_ALREADY_RUNNING` | Check the previous job log and wait for the current or queued invocation. Locks release when their owning processes finish. Preserve lock files while any instance might be active. |
| Old archives stay | Confirm a verified new archive finished at the affected destination, post-commands succeeded, retention is positive, and names match the current job's format. Check permission for removal and `RETENTION_FAILED`. |
| Old logs stay | Check `logging.retention_days`, the daily cleanup schedule, the log mount's writability, and file modification times. Active logs and unrelated files are kept. |

## Security and limitations

- Restrict write access to destination roots, log directories, state, the configuration file, and any trusted hook code. The engine rejects obvious path and mount conflicts, but safe operation assumes an administrator controls these roots and their mounts throughout each run.
- Enable automatic host-path creation only for ordinary local output and state directories. Check the original host paths before starting the service, and verify that any external drive or network share is mounted and has its expected sentinel.
- Preserve access boundaries with read-only source mounts and narrowly scoped writable destinations. Docker socket access effectively grants administrative host access. The default deployment excludes the socket; examples that export from other containers explicitly add it.
- Keep SSH keys dedicated to backup, verify host keys independently, and grant the remote user only its backup directory and necessary commands. Protect broker credentials, exports, archives and logs. Tar.gz compression provides no encryption at rest.
- Mirrors are in-place synchronizations, with file-level replacement and no shared point-in-time snapshot. Quiesce applications, export through supported clients, or make a filesystem snapshot available as a source when consistency is required.
- External identity checks apply to the mount seen by the container. Keep a sentinel unique to the underlying drive. Archive and log names must remain in their normal format for automatic pruning.
- Backup activity, including scheduled or manual execution, has no automatic job retries or missed-run recovery. MQTT reports are operational information. Test a restore independently to verify data and application consistency.
- Extra destinations reduce the chance of losing a single copy. Copies reachable with the same credentials or mounted write access remain vulnerable to compromise or ransomware. Immutable and offline storage require independent controls.

## Running directly on Linux

Install Bash 5+, GNU coreutils, GNU findutils, GNU tar/gzip, util-linux, procps, rsync, OpenSSH client, jq, tzdata, Mike Farah yq v4, and Supercronic. Add mosquitto-clients when using MQTT or Docker CLI when a hook needs it. See the [Dockerfile](Dockerfile) for pinned yq and Supercronic releases and their SHA-256 digests. Native runs use the effective operator's privileges and filesystem paths.

```bash
state_root="${XDG_STATE_HOME:-$HOME/.local/state}/docker-backup"
export HOST_ROOT=''
export BACKUP_CONFIG="$PWD/config.yaml"
export BACKUP_STATE_DIR="$state_root/state"
export BACKUP_RUN_DIR="$state_root/run"
bash scripts/backup.sh --validate
bash scripts/backup.sh --job documents --dry-run
bash scripts/backup.sh --job documents
bash scripts/entrypoint.sh
```

Set the configuration's log and output paths to directories writable by the selected user before running these commands. On bare Linux, place the native scheduler under your preferred supervisor if it should start at boot.

## Development and testing

```bash
docker build -t docker-backup:local .
docker build --target test -t docker-backup:test .
docker run --rm -v "$PWD:/repo:ro" docker-backup:test bash /repo/tests/check.sh
docker run --rm docker-backup:test
bats --print-output-on-failure tests/docker
```

The test image contains Bats, ShellCheck, and loopback MQTT and SSH services. The Docker suite runs from a Linux host with Bats, Docker, and Compose. It uses generated host paths and temporary named state volumes to exercise fresh Compose startup, missing binds, recreation, and a real minute-scheduled run. CI checks the YAML, ShellCheck, unit and integration suites, and local builds. The release workflow is separate and builds amd64 and arm64 images for GHCR when a maintainer pushes a version tag.

The implementation uses Bash to orchestrate tools, yq to parse YAML, jq to validate and produce JSON, and a private state volume with atomically replaced JSON files. See [DESIGN.md](DESIGN.md) for safety decisions and [CHANGELOG.md](CHANGELOG.md) for release history.
