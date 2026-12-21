# backupeverything

English · [Magyar](README.hu.md)

backupeverything mirrors Linux files and directories with rsync. Configure sources, destinations, and schedules in `config.yaml`. The same file can define database exports, archives, and monitoring.

## Contents

- [Deploy from a published image](#deploy-from-a-published-image)
- [Interactive configuration editor](#interactive-configuration-editor)
- [Quick start](#quick-start)
- [How backups work](#how-backups-work)
- [Host filesystem and mounts](#host-filesystem-and-mounts)
- [Jobs and schedules](#jobs-and-schedules)
- [Practical examples](#practical-examples)
- [Database exports and consistency](#database-exports-and-consistency)
- [SSH connections](#ssh-connections)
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

## Deploy from a published image

Use a dedicated deployment directory. After selecting an image, run `docker compose run --rm configurator` to create or edit the configuration before starting the service. See the [editor walkthrough](#interactive-configuration-editor).

| File | What to use |
| --- | --- |
| `docker-compose.yaml` | Save [docker-compose.image.example.yaml](docker-compose.image.example.yaml) under this name. |
| `config.yaml` | Create it with the editor, keep your existing file or adapt the [minimal example](examples/minimal/config.yaml). Make sure the sources and any required destination and log directories exist. |
| `.env` | Start from [.env.example](.env.example). Set `BACKUP_HOST_ROOT` if you want to expose a smaller existing host tree. |

### Choose an image

Set one `BACKUP_IMAGE` line in `.env`. The pull-based Compose file defaults to `latest-legacy`. The repository's own `docker-compose.yaml` and the selective examples build locally and use `BACKUP_BASE_IMAGE` instead.

| Profile | Current image | Rollback image |
| --- | --- | --- |
| Debian Trixie slim, Linux amd64 and arm64 | `ghcr.io/redakker/backupeverything:latest` | `ghcr.io/redakker/backupeverything:previous` |
| Rocky Linux 8, Linux amd64 only | `ghcr.io/redakker/backupeverything:latest-legacy` | `ghcr.io/redakker/backupeverything:previous-legacy` |

This example uses the modern image and limits the host tree to `/mnt`.

```dotenv
BACKUP_IMAGE=ghcr.io/redakker/backupeverything:latest
BACKUP_HOST_ROOT=/mnt
```

For the Debian 9 host with kernel `4.9.0-11-amd64` and Docker Engine 19.03.15 (API 1.40), use `BACKUP_IMAGE=ghcr.io/redakker/backupeverything:latest-legacy`. The legacy image uses a single Docker Schema 2 manifest with gzip layers. Verify the pull, scheduler and any Docker socket hooks on the actual host. CI uses a newer kernel and Docker daemon.

### Install, update or roll back

From the deployment directory, run these commands for the first installation and each update. Keep the same Compose project name when switching from a local build so you keep the existing `state` volume.

```bash
docker compose pull backup && docker compose up -d --no-build backup
docker compose ps backup
docker compose logs --tail=80 backup
```

To roll back, change the tag in `.env` from `latest-legacy` to `previous-legacy` or from `latest` to `previous`. Repeat the commands above. To return to the current image, restore the original tag and repeat the commands. A shell variable named `BACKUP_IMAGE` overrides `.env`. Rolling back the image leaves your configuration, state and backups in place. The rollback tags move with subsequent publications.

The editor updates with the backup image. The next editor session uses the selected image according to the pull policy. A mutable tag can point to a different digest from the running container. After pulling an update, use `docker compose up -d --force-recreate backup` to put the service on the intended version.

### How publication works

Each push to `main` starts [CI](.github/workflows/ci.yaml). The modern and legacy builds must both pass their checks, including Compose, unit, service and Docker integration tests. The modern job also runs ShellCheck and configuration checks. Pull requests only build and test. To run manually, select **Actions → CI → Run workflow** and choose a branch. Only the current commit on `main` can publish. Selecting `cleanup_dry_run` still publishes images but lists obsolete versions without deleting them.

Buildx stages both images by digest. Before replacing a changed image, CI copies its exact manifest to the matching rollback tag. Each profile gets a rollback tag on its first change after initial publication. An unchanged digest leaves that tag alone. Tag updates are independent. If a run fails partway through, check the logged digests and rerun CI on `main` after fixing the error.

After verifying both profiles, CI previews untagged versions with [ghcr-cleanup-action](https://github.com/dataaxiom/ghcr-cleanup-action/tree/ac45a8c04b1eb4b27974ca79a0a74f344c93664b). CI checks the preview against every tag and its dependencies, including platform manifests, attestations and manually tagged images. If the preview includes a protected digest, cleanup stops. Otherwise the action removes obsolete versions and CI checks the images again. Avoid editing tags while the workflow runs.

### GHCR setup and troubleshooting

- **First publication.** A public repository can have a private package. After the first push succeeds, open **Packages → backupeverything → Package settings → Danger Zone → Change visibility** and select **Public** to enable anonymous pulls. [GitHub documents this change as irreversible](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility#configuring-visibility-of-packages-for-your-personal-account).
- **`manifest unknown`.** Check `docker compose config --images` and the package's tags. Confirm that CI published the requested profile. On a first deployment use its current tag. A local build or a successful pull request alone creates no GHCR tags.
- **`unauthorized` or `denied` on pull.** Check package visibility. For a public package, try `docker --config "$(mktemp -d)" pull ghcr.io/redakker/backupeverything:latest-legacy` to rule out stale credentials. Substitute the intended tag.
- **CI cannot push or delete.** Check that the package is linked to `redakker/backupeverything` and review **Package settings → Manage Actions access**. The workflow uses the built-in `GITHUB_TOKEN` with `packages: write` for publication and cleanup. [Deleting versions requires the repository to have admin access to the package](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-in-a-github-actions-workflow). A cleanup error can occur after both new images are already live.

## Interactive configuration editor

**For Docker deployments, start here.** Put the [published-image Compose file](docker-compose.image.example.yaml) in the deployment directory as `docker-compose.yaml` and select the image in `.env` as described above. Keep your existing `config.yaml` there or let the editor create it before the first startup. You only need Docker and Compose on the host. Both images include the editor, validator and tools. You can skip the Git checkout and separate script download.

```bash
docker compose run --rm configurator
```

The `tools` profile is selected automatically when you name the service. Ordinary `docker compose up -d` leaves it out. The temporary editor container has network access for SSH setup and checks. It exits when you close the editor. It works whether `backup` is running or stopped. With an older Compose file, add the `configurator` service from the matching example and pull an image that includes the editor. In a local checkout, both services use the same runtime build settings. Rebuild the editor with `docker compose run --rm --build configurator` after source changes.

### Create or edit jobs

Here is an abbreviated first session. Use your own paths within the selected host tree.

```text
 BACKUPEVERYTHING  /  Configuration Editor
 Configuration  /config/config.yaml
 Project        backup-everything
 Backend        Docker / legacy
 Backup jobs    0 configured / 0 enabled
 Status         No unsaved changes
 Validation     New draft

 MAIN MENU
   1. General settings
   2. Scheduler settings
   3. Logging settings
   4. MQTT settings
   5. Default job settings
   6. Manage backup jobs
   7. Validate configuration
   8. Preview configuration and changes
   9. Save configuration
  10. SSH Connections
   0. Exit
Select an option > 6
Job number or action > a

 CREATE BACKUP JOB / Step 1 of 5 - Job name
Unique job name > documents
Schedule type > 7
Time (HH:MM) > 03:00
[SUCCESS] Schedule configured in draft. Daily at 03:00 (0 3 * * *)
First source file or directory > /srv/documents
Another source path, e to edit, Enter to finish >
Mirror destination > /mnt/backup/documents
Add job to draft? (y / a advanced / :b back / n cancel) > y
[SUCCESS] Job 'documents' added to the draft.
```

- Enter a source per line, then press Enter on a blank line. The schedule menu also covers minute and hour intervals, weekly and monthly schedules and custom five-field cron. Steps restart at calendar boundaries. Check the timezone under **General settings**.
- Choose `a` at review for advanced settings. In an existing deployment choose **6** and a job number. Edit protected sources, mirror creation (`15`), exclusions, sync and deletion, archives, local or SSH copies, mount guards and commands. Prepare missing directories or explicitly enable `force` on each supported destination. The editor creates no backup directories. Use `c` in the job list to clone into a separate mirror. A clone starts disabled and needs disjoint write paths even while disabled. Review inherited archive and copy destinations. Use `m` to move a job.
- Press Enter to keep a value. `0` accepts a section and goes back, `:b` goes back, `:c` cancels the current section or wizard. Use `:u` to unset optional fields and `:i` to inherit. Double a leading colon to enter a literal token, for example `::c`. In a list, enter a number to edit, `a` to add, `m` to move and `r` to remove. `x` writes an empty list where allowed.
- **5** changes global job defaults. Nested maps merge field by field. Editing an inherited list replaces the whole list for that job. For instance, `exclude: []` clears all exclusions while `:i` restores inheritance. Review the origin labels and effective configuration when changing defaults.
- At a command prompt use `:m` for multiline input. End with `:end` alone, use `::end` for a literal terminator and add a final blank line for a trailing newline. Commands are stored literally and run later with the backup service's privileges. Configure MQTT credentials separately. Enter only variable names or file paths. The editor never reads referenced MQTT secrets, runs hooks or contacts the broker. SSH access occurs only during setup, connection tests and managed destination checks.
- Return to the main menu. **7** checks the draft with the engine schema, timezone data, path conflict rules and Supercronic. **8** shows changes, effective settings or job summaries. Raw YAML can expose commands and requires confirmation. **9** validates again and asks before writing. **0** offers to save, discard or return if you have unsaved changes. You can still edit YAML manually.

### Save and apply

With the default Compose mounts, `/config/config.yaml` in the editor is **`config.yaml` next to the Compose file on the host**. After **9**, confirm with `y`. Wait for `[SUCCESS] Configuration saved to /config/config.yaml`. Validation alone leaves the draft in memory. If saving fails, **8 → 1** lets you review the raw draft before leaving. It may contain sensitive commands. Discarding the draft or removing the container loses unsaved changes.

Choose a trusted, writable configuration directory. The editor needs the whole directory for locking, private temporary files, backups and atomic replacement. The default bind exposes neighboring files including `.env` and Compose YAML. The editor leaves them alone, but the bind gives access to them. Keep personal SSH keys elsewhere. Managed keys live under the shared `data/ssh` directory. The backup service only needs a read-only file bind.

**WSL and dedicated configuration directories.** Some Windows drives under `/mnt` report mode `0777` even for private files. The editor refuses to write the draft there. You can keep the checkout on the Windows drive. With the repository or published-image Compose file, choose an existing Linux directory for both services. For a new deployment, run these commands from the Compose directory.

```bash
export BACKUP_CONFIG_DIR="$HOME/.config/backupeverything"
mkdir -p -m 700 "$BACKUP_CONFIG_DIR"
docker compose run --rm configurator
```

In a checkout with local code changes, use `docker compose run --rm --build configurator`. The host file is now `$BACKUP_CONFIG_DIR/config.yaml`. Keep the variable exported for subsequent Compose commands or put `BACKUP_CONFIG_DIR=/home/youruser/.config/backupeverything` with your actual absolute path in the deployment's `.env`. Changing this setting does not move existing files. Copy an existing configuration securely before switching. Selective examples still use their own directory. For native use, pass `--config "$BACKUP_CONFIG_DIR/config.yaml"` explicitly.

The default Compose user is the image user (root). A new file uses mode `0600` and, as container root, the mounted directory's UID/GID. Existing files and timestamped backups retain ownership and permissions. If preservation fails, check access to the file and directory. Use the backup runtime user for SSH management. For YAML-only edits you can also run as your Linux user.

```bash
docker compose run --rm --user "$(id -u):$(id -g)" configurator
```

A changed file gets a sibling backup such as `config.yaml.bak.20261215-232000` with a suffix on collision. Keep these private and manage their retention yourself. Unchanged files are left untouched. Saving requires regular files, directory `flock`, hard links and atomic rename. Avoid symlinks, hard-linked configurations and filesystems that cannot preserve Unix permissions. Advisory locks coordinate editors sharing the directory. Other programs can ignore them. If a change is detected, reopen and reconcile your edits. On invalid YAML or unsupported tags, anchors or aliases, correct the original manually or restore a known good backup before reopening. Comments and layout can change, especially after reordering or regenerating YAML.

Docker validation cannot inspect host files in the isolated editor. A valid configuration says nothing about live mounts, permissions, free space, authentication, backup or restore success. Check the actual deployment and review a dry run, especially before enabling deletion. The editor never restarts the service. For a first installation, after saving and preparing the data paths, run this on the host.

```bash
docker compose up -d backup
```

After editing an existing deployment, **recreate the service**. An individual file bind can still point to the old inode after atomic replacement, and the scheduler uses a startup snapshot. A restart alone may miss the change. Enabled `run_on_startup` jobs may run immediately.

```bash
docker compose up -d --force-recreate backup
docker compose ps backup
docker compose logs --tail=80 backup
```

### Direct Docker and native Linux

Run one of these commands from the configuration directory. The first uses the modern image and the second uses legacy. `/config` maps to that directory, so the file and its backups outlive the container. Docker and Compose can pull a missing image according to their pull policy. The daemon needs registry access for a pull.

```bash
docker run --rm -it --log-driver none \
  -e TERM="${TERM:-xterm}" -e NO_COLOR \
  -v "$PWD:/config" -v "$PWD/data:/data" \
  --entrypoint /usr/local/bin/backup-config \
  ghcr.io/redakker/backupeverything:latest \
  --config /config/config.yaml
```

```bash
docker run --rm -it --log-driver none \
  -e TERM="${TERM:-xterm}" -e NO_COLOR \
  -v "$PWD:/config" -v "$PWD/data:/data" \
  --entrypoint /usr/local/bin/backup-config \
  ghcr.io/redakker/backupeverything:latest-legacy \
  --config /config/config.yaml
```

For native execution use the [single Bash script](backupeverything-config.sh). The default file is beside the resolved script, even from a different working directory.

```bash
./backupeverything-config.sh
bash backupeverything-config.sh
./backupeverything-config.sh --config /srv/backup/config.yaml
NO_COLOR=1 ./backupeverything-config.sh
./backupeverything-config.sh --help
```

The launcher supports Bash 4.4. Local editing needs the matching engine libraries beside the script under `scripts/lib` or from a compatible `backup` on `PATH`, Mike Farah yq v4, jq 1.6+, Supercronic, tzdata, GNU coreutils, cmp and util-linux. See [native operation](#running-directly-on-linux) for the full engine requirements. Set `HOST_ROOT=''` for direct Linux paths. Native CLI runs read the file on the next invocation. Restart a supervised scheduler to refresh its snapshot.

With just the script or missing tools, the launcher can delegate the entire session to the selected local Docker image. Like the backup service, it uses the image user (root by default) and mounts `data` under the configuration directory at `/data`. It asks before pulling a missing image. Export `BACKUP_IMAGE` or use a literal assignment in the configuration directory's `.env`. The shell wins. Use the legacy tag on Debian 9. The published default is `latest-legacy`. For complex Compose interpolation, export resolved values or invoke Compose directly. The launcher never sources `.env`. If no backend is available it exits without saving.

Use `--no-color`, `NO_COLOR` or `TERM=dumb` for plain text. Piped sessions also use plain text. Editor exits are `0` for normal exit or explicit discard, `1` for input or file failure including EOF, `2` for usage, `3` for unavailable backend, `130` for SIGINT and `143` for SIGTERM. Docker may return its own launch errors.

## Quick start

### Installation

Clone the repository on a Linux host with Docker and Compose. From the checkout, copy the minimal YAML example.

```bash
cp examples/minimal/config.yaml config.yaml
```

### Configuration

Edit `config.yaml` and set `sources`, `destination`, and `schedule`. Use paths beginning with `/` relative to the selected host root.

```yaml
jobs:
  - name: documents
    schedule: "0 * * * *"
    sources:
      - /srv/backupeverything/source
    destination: /srv/backupeverything/backups/documents
    # force: true
```

Sources must exist when the job runs. Create the destination directory ahead of time, or add `force: true` to that job to let it create the destination. Once the destination exists, the backup can create its normal file and directory structure inside it.

The default Compose file mounts the host's `/` read-write. To expose only a smaller tree, set the following in `.env`.

```dotenv
BACKUP_HOST_ROOT=/mnt
```

With this setting, the YAML path `/srv/photos` points to `/mnt/srv/photos` on the host. The YAML stays the same. Ensure the container can read the source and write to the destination.

### Starting the application

```bash
docker compose up -d --build
```

Compose mounts `config.yaml` read-only and stores state and default run logs in a named volume. The supplied job runs at minute 0 of each hour in UTC.

### Docker Engine 19.03

The legacy build targets the amd64 host running Debian 9, Linux 4.9, Docker Engine 19.03.15 (API 1.40), and Docker Compose v2.20.3. Add this setting to the `.env` next to the Compose file, including when you deploy a selective example.

```dotenv
BACKUP_BASE_IMAGE=rockylinux/rockylinux:8
```

Use Docker’s classic builder and fetch current packages for each image update. Run the container with Docker’s default seccomp profile.

```bash
DOCKER_BUILDKIT=0 docker compose build --pull --no-cache backup
docker compose up -d --no-build
```

On a modern host, omit `BACKUP_BASE_IMAGE` to use the default Debian Trixie image. See [DESIGN.md](DESIGN.md#docker-builds) for the base image and Docker CLI choices.

### Verifying the first backup

Wait for the first scheduled run or run these optional checks from the checkout.

```bash
docker compose exec backup backup --validate
docker compose exec backup backup --job documents --dry-run
docker compose exec backup backup --job documents
docker compose exec backup backup --list-jobs
docker compose logs --tail=80 backup
```

The dry run checks sources and destinations without creating anything. Look for `status=success` after a real run.

### Optional demo setup

Use the minimal YAML as shipped and create an isolated demo tree under the checkout.

```bash
demo="$PWD/demo-host/srv/backupeverything"
mkdir -p "$demo/source" "$demo/backups/documents"
printf 'Hello from the source\n' > "$demo/source/hello.txt"
realpath demo-host
```

Set `BACKUP_HOST_ROOT` to the printed path in `.env`, then start Compose. After the first backup, compare the sample with its mirror.

```bash
sudo cmp "$demo/source/hello.txt" \
  "$demo/backups/documents/srv/backupeverything/source/hello.txt"
```

### Advanced usage

Use the [practical examples](#practical-examples) for multiple jobs, archives, external and remote copies, databases, and monitoring. The examples demonstrate selective binds with read-only sources. Reserve at least 1024 MiB on the backup filesystem for the default space check.

<details>
<summary>Show the complete Compose file</summary>

```yaml
services:
  backup:
    build: &runtime
      context: .
      target: runtime
      args:
        BACKUP_BASE_IMAGE: ${BACKUP_BASE_IMAGE:-debian:trixie-slim}
    init: true
    restart: unless-stopped
    stop_grace_period: 2m
    environment:
      HOST_ROOT: /host
    volumes:
      - ./data:/data
      - type: bind
        source: "${BACKUP_HOST_ROOT:-/}"
        target: /host
        bind:
          create_host_path: false
      - type: bind
        source: "${BACKUP_CONFIG_DIR:-.}/config.yaml"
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

  configurator:
    build: *runtime
    profiles: [tools]
    entrypoint: ["/usr/local/bin/backup-config"]
    command: ["--config", "/config/config.yaml"]
    environment:
      TERM: ${TERM:-xterm}
      NO_COLOR:
      BACKUP_HOST_ROOT: "${BACKUP_HOST_ROOT:-/}"
    volumes:
      - ./data:/data
      - type: bind
        source: "${BACKUP_CONFIG_DIR:-.}"
        target: /config
        bind:
          create_host_path: false
    read_only: true
    tmpfs: [/tmp]
    security_opt: ["no-new-privileges:true"]
    cap_drop: [ALL]
    cap_add: [CHOWN, DAC_OVERRIDE, FOWNER]
    healthcheck:
      disable: true
    logging: {driver: "none"}
    stdin_open: true
    tty: true
    restart: "no"

volumes:
  state:
```

</details>

## How backups work

1. Startup validates the configuration, takes a private snapshot, generates and checks the crontab, and runs any startup jobs. Supercronic then runs in the foreground.
2. Each run locks its job and, by default, waits for the global lock. It opens a run log, records `running`, checks its primary destination, and runs any pre-commands.
3. Before synchronization the engine checks the destination again and checks all sources. Each source is synchronized to its own subtree or file. The default mirror keeps extra files.
4. The engine builds any requested archive from the job’s mirrored entries, verifies it, and attempts each copy independently. An SSH copy can also sync those entries directly with rsync.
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

Compose binds the directory selected by `BACKUP_HOST_ROOT` to `/host` in the container. Every local YAML path starts with `/` and is resolved inside that mount. The application adds its existing `HOST_ROOT=/host` prefix. With no override, paths in YAML match the host's absolute paths. For native Linux runs with `HOST_ROOT=''`, YAML paths always resolve from the host's `/`.

| Path in `config.yaml` | Host path with the default mount | Host path with `BACKUP_HOST_ROOT=/mnt` |
| --- | --- | --- |
| `/srv/photos` | `/srv/photos` | `/mnt/srv/photos` |
| `/backup/photos` | `/backup/photos` | `/mnt/backup/photos` |

This mapping also applies to configured log directories, local copies, archive directories, mount checks, and secret files. Remote SSH destinations use the remote host's paths.

The selected mount root must already exist and is writable wherever the container has permission. Use a smaller mount root to limit exposure. For separate read-only source mounts and narrowly scoped write access, use an example with explicit binds. Put each bind at `/host` plus the path used in its YAML configuration, and set `bind.create_host_path: false`. Prepare the bind roots before startup. A job with `force: true` can create its destination under an existing writable bind. [Docker bind mounts](https://docs.docker.com/engine/storage/bind-mounts/)

Recreate the service with `docker compose up -d --force-recreate backup` after changing the mount root or replacing the configuration file. A restart reloads changes written directly to the existing bind-mounted YAML file.

### External filesystems

A Docker bind can point at an ordinary directory on the system disk even if an external drive or network share was expected there. Keep `bind.create_host_path: false` for these mounts and for any bind that depends on their identity. Confirm the filesystem is mounted on the host, then place a unique marker such as `/mnt/backup-ssd/.backupeverything-drive` on that filesystem. Set `required_mount` and `sentinel` on each source, mirror, archive, or local copy that relies on it. In Docker, the engine requires the exact mountpoint to be exposed and the sentinel to match on the same visible mount. Native Linux can verify an exact mountpoint without a sentinel. A sentinel by itself is also supported and must be on the mount covering the data path. [External drive example](examples/external-drive/README.md)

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

Each directory contains a complete Compose file, config, environment example, and operating instructions. Use the sample paths or point both YAML files at your own data. Prepare the bind roots and any listed external resources before starting the examples.

| Example | What it demonstrates |
| --- | --- |
| [Simple directory](examples/minimal/README.md) | Hourly local backup and manual verification |
| [Multiple sources](examples/multiple-sources/README.md) | Two source roots and both path layouts |
| [Independent jobs](examples/multiple-jobs/README.md) | Documents every 30 minutes, application every two hours, system settings weekly |
| [Exclusions and deletion](examples/exclusions/README.md) | Source-root patterns and dry-run deletion output |
| [Compressed archives](examples/archives/README.md) | Daily tar.gz with five retained archives |
| [External drive](examples/external-drive/README.md) | Exact mount and sentinel verification, independent retention |
| [Remote SSH](examples/remote-backup/README.md) | SSH key setup, temporary tar.gz uploads with remote retention, and plain rsync |
| [Databases](examples/databases/README.md) | MariaDB, MySQL, PostgreSQL, and SQLite exports |
| [MQTT](examples/mqtt/README.md) | Optional broker authentication and status |
| [Home Assistant](examples/home-assistant/README.md) | Sensors, failure notifications, and an overdue check |
| [Homelab](examples/homelab/README.md) | Multiple schedules, hooks, mirrors, archives, drive and SSH copies, and TLS MQTT |

## Database exports and consistency

Hooks run in order inside the backup process environment using `bash -c`. They may call a client already installed in an application container using `docker exec`. For database exports, write a temporary file in the final dump's directory and rename it only if the dump succeeds. Bind that directory read-write into the exporting container and read-only into the backup container, so the engine can recheck and copy the final file. A container-internal path or Docker-managed volume is visible to the backup process only if explicitly exposed.

Keep the connection details in a private client option file, `.pgpass`, an existing local authentication mechanism, or a secret store. A relational database requires a consistent export strategy for the data being backed up. MariaDB/MySQL `--single-transaction` suits transactional tables when concurrent schema changes are avoided. Coordinate writes to nontransactional tables. `pg_dump` exports one PostgreSQL database. Capture roles and tablespaces separately with `pg_dumpall --globals-only` if they are needed. SQLite's CLI can dump or back up a database through its connection. Copying active database files can capture data and journals from different points in time.

A pre-command normally stops the job on failure. `continue_on_error: true` permits subsequent commands, records the error, and yields at best a partial result. A failed post-command yields a failed run and suppresses retention for that run. Its `continue_on_error` option permits later post-commands. Initial timeout is 300 seconds per command. Hooks receive empty stdin and can supply their own input with redirects or heredocs. When a job is interrupted, local hook processes are signaled. Commands launched through Docker or another remote service can outlive their local client, so design exports to tolerate retries. Hook text is excluded from logs and redacted in dry runs. Hook output goes directly to the run log and container logs. Avoid printing secrets or enabling shell tracing.

## SSH connections

The SSH client inside a container has its own home directory. Your host's private keys and trusted host list are unavailable there unless you explicitly share them. The editor and the backup service share the existing `./data:/data` bind. You can use [selective source and destination binds](examples/remote-backup/docker-compose.yaml) without mounting the host root or the host's `~/.ssh`.

### Set up the first backup

In this example the local process runs as **root**. On `backup.example.com` it logs in as **backupuser**, an ordinary user. Give that account a writable directory such as `/home/backupuser/backup` and access to Bash, rsync and GNU coreutils. Create the directory on the server first.

1. With the [image-only Compose file](docker-compose.image.example.yaml), run `docker compose run --rm configurator` in a terminal. No checkout is needed. You can also use [docker run -it](#direct-docker-and-native-linux). Use an image with this menu and the current editor mounts and networking. On Linux, run `HOST_ROOT='' ./backupeverything-config.sh --config /srv/backup/config.yaml` with the same user and `BACKUP_STATE_DIR` as the native backup. Install `ssh`, `ssh-keygen`, `ssh-keyscan` and `ssh-copy-id` there.
2. Select **10 SSH Connections → 2 Add SSH connection**. Enter `offsite`, `backup.example.com`, the SSH port (Enter for 22) and `backupuser`. The editor creates a dedicated ED25519 key pair without a passphrase so scheduled jobs can use it unattended.
3. **Check the SHA256 fingerprint independently.** Ask the administrator over a trusted channel or compare it on the server console. For ED25519 run `ssh-keygen -E sha256 -lf /etc/ssh/ssh_host_ed25519_key.pub`. Use the corresponding host public key file if the editor shows another algorithm. A network scan alone cannot prove identity. Confirm only an exact match.
4. Review the privacy notice and confirm installation. `ssh-copy-id` installs the public key for `backupuser`. The standard SSH client may ask for that user's password once, directly in the terminal. BackupEverything never reads or logs it. Neither the script nor the container stores it. If password login is unavailable, ask the server administrator to authorize `data/ssh/offsite/id_ed25519.pub`, then retry with the same name.
5. The editor verifies passwordless login before adding the connection to the draft. Choose **0 → 6 Manage backup jobs**, create or select a job, then **11 Local and SSH copies → a → 2**. Name the copy, select `offsite` and enter `/home/backupuser/backup`. You can create a connection here too. In an existing SSH copy use **8 Select SSH connection**. Going back checks that the directory is writable and searchable without creating it.
6. Return to the main menu, choose **9 Save configuration** and confirm. For a running Compose service use `docker compose up -d --force-recreate backup` to refresh its snapshot. Restart a native scheduler through its supervisor.

The resulting configuration can look like this. The local source and mirror must already exist here.

```yaml
ssh_connections:
  offsite:
    host: backup.example.com
    port: 22
    username: backupuser

jobs:
  - name: documents
    schedule: "0 3 * * *"
    sources: [/srv/documents]
    destination: /mnt/backup/documents
    # SSH key authentication is required. Use SSH Connections > Add SSH connection first.
    # The editor installs and verifies the key. Credentials stay in data/ssh, never the password.
    copies:
      - name: nightly
        connection: offsite
        destination: /home/backupuser/backup
        retention_count: 14
```

Reuse `connection: offsite` across jobs with separate, non-overlapping remote directories. Leave out `connection` for existing `backup@vault:/srv/archives/photos` destinations. They still use the runtime's OpenSSH configuration, aliases and credentials. Keep any existing dedicated credential bind for those copies. Enter that full string at the connection selector to keep using legacy syntax. Managed connections ignore unrelated SSH configuration and agents. Only local interactive setup installs keys. MQTT publishes status and monitoring data and has no configuration or SSH management commands.

### Protect, test or remove a connection

- **Storage.** Docker uses `./data/ssh/offsite/` beside the Compose file, even with a separate `BACKUP_CONFIG_DIR`. Native Linux uses `$BACKUP_STATE_DIR/data/ssh/offsite/`. Spaces are supported in this path. Avoid quotes, backslashes, backticks, `# backupeverything

English · [Magyar](README.hu.md)

backupeverything mirrors Linux files and directories with rsync. Configure sources, destinations, and schedules in `config.yaml`. The same file can define database exports, archives, and monitoring.

## Contents

- [Deploy from a published image](#deploy-from-a-published-image)
- [Interactive configuration editor](#interactive-configuration-editor)
- [Quick start](#quick-start)
- [How backups work](#how-backups-work)
- [Host filesystem and mounts](#host-filesystem-and-mounts)
- [Jobs and schedules](#jobs-and-schedules)
- [Practical examples](#practical-examples)
- [Database exports and consistency](#database-exports-and-consistency)
- [SSH connections](#ssh-connections)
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

## Deploy from a published image

Use a dedicated deployment directory. After selecting an image, run `docker compose run --rm configurator` to create or edit the configuration before starting the service. See the [editor walkthrough](#interactive-configuration-editor).

| File | What to use |
| --- | --- |
| `docker-compose.yaml` | Save [docker-compose.image.example.yaml](docker-compose.image.example.yaml) under this name. |
| `config.yaml` | Create it with the editor, keep your existing file or adapt the [minimal example](examples/minimal/config.yaml). Make sure the sources and any required destination and log directories exist. |
| `.env` | Start from [.env.example](.env.example). Set `BACKUP_HOST_ROOT` if you want to expose a smaller existing host tree. |

### Choose an image

Set one `BACKUP_IMAGE` line in `.env`. The pull-based Compose file defaults to `latest-legacy`. The repository's own `docker-compose.yaml` and the selective examples build locally and use `BACKUP_BASE_IMAGE` instead.

| Profile | Current image | Rollback image |
| --- | --- | --- |
| Debian Trixie slim, Linux amd64 and arm64 | `ghcr.io/redakker/backupeverything:latest` | `ghcr.io/redakker/backupeverything:previous` |
| Rocky Linux 8, Linux amd64 only | `ghcr.io/redakker/backupeverything:latest-legacy` | `ghcr.io/redakker/backupeverything:previous-legacy` |

This example uses the modern image and limits the host tree to `/mnt`.

```dotenv
BACKUP_IMAGE=ghcr.io/redakker/backupeverything:latest
BACKUP_HOST_ROOT=/mnt
```

For the Debian 9 host with kernel `4.9.0-11-amd64` and Docker Engine 19.03.15 (API 1.40), use `BACKUP_IMAGE=ghcr.io/redakker/backupeverything:latest-legacy`. The legacy image uses a single Docker Schema 2 manifest with gzip layers. Verify the pull, scheduler and any Docker socket hooks on the actual host. CI uses a newer kernel and Docker daemon.

### Install, update or roll back

From the deployment directory, run these commands for the first installation and each update. Keep the same Compose project name when switching from a local build so you keep the existing `state` volume.

```bash
docker compose pull backup && docker compose up -d --no-build backup
docker compose ps backup
docker compose logs --tail=80 backup
```

To roll back, change the tag in `.env` from `latest-legacy` to `previous-legacy` or from `latest` to `previous`. Repeat the commands above. To return to the current image, restore the original tag and repeat the commands. A shell variable named `BACKUP_IMAGE` overrides `.env`. Rolling back the image leaves your configuration, state and backups in place. The rollback tags move with subsequent publications.

The editor updates with the backup image. The next editor session uses the selected image according to the pull policy. A mutable tag can point to a different digest from the running container. After pulling an update, use `docker compose up -d --force-recreate backup` to put the service on the intended version.

### How publication works

Each push to `main` starts [CI](.github/workflows/ci.yaml). The modern and legacy builds must both pass their checks, including Compose, unit, service and Docker integration tests. The modern job also runs ShellCheck and configuration checks. Pull requests only build and test. To run manually, select **Actions → CI → Run workflow** and choose a branch. Only the current commit on `main` can publish. Selecting `cleanup_dry_run` still publishes images but lists obsolete versions without deleting them.

Buildx stages both images by digest. Before replacing a changed image, CI copies its exact manifest to the matching rollback tag. Each profile gets a rollback tag on its first change after initial publication. An unchanged digest leaves that tag alone. Tag updates are independent. If a run fails partway through, check the logged digests and rerun CI on `main` after fixing the error.

After verifying both profiles, CI previews untagged versions with [ghcr-cleanup-action](https://github.com/dataaxiom/ghcr-cleanup-action/tree/ac45a8c04b1eb4b27974ca79a0a74f344c93664b). CI checks the preview against every tag and its dependencies, including platform manifests, attestations and manually tagged images. If the preview includes a protected digest, cleanup stops. Otherwise the action removes obsolete versions and CI checks the images again. Avoid editing tags while the workflow runs.

### GHCR setup and troubleshooting

- **First publication.** A public repository can have a private package. After the first push succeeds, open **Packages → backupeverything → Package settings → Danger Zone → Change visibility** and select **Public** to enable anonymous pulls. [GitHub documents this change as irreversible](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility#configuring-visibility-of-packages-for-your-personal-account).
- **`manifest unknown`.** Check `docker compose config --images` and the package's tags. Confirm that CI published the requested profile. On a first deployment use its current tag. A local build or a successful pull request alone creates no GHCR tags.
- **`unauthorized` or `denied` on pull.** Check package visibility. For a public package, try `docker --config "$(mktemp -d)" pull ghcr.io/redakker/backupeverything:latest-legacy` to rule out stale credentials. Substitute the intended tag.
- **CI cannot push or delete.** Check that the package is linked to `redakker/backupeverything` and review **Package settings → Manage Actions access**. The workflow uses the built-in `GITHUB_TOKEN` with `packages: write` for publication and cleanup. [Deleting versions requires the repository to have admin access to the package](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-in-a-github-actions-workflow). A cleanup error can occur after both new images are already live.

## Interactive configuration editor

**For Docker deployments, start here.** Put the [published-image Compose file](docker-compose.image.example.yaml) in the deployment directory as `docker-compose.yaml` and select the image in `.env` as described above. Keep your existing `config.yaml` there or let the editor create it before the first startup. You only need Docker and Compose on the host. Both images include the editor, validator and tools. You can skip the Git checkout and separate script download.

```bash
docker compose run --rm configurator
```

The `tools` profile is selected automatically when you name the service. Ordinary `docker compose up -d` leaves it out. The temporary editor container has network access for SSH setup and checks. It exits when you close the editor. It works whether `backup` is running or stopped. With an older Compose file, add the `configurator` service from the matching example and pull an image that includes the editor. In a local checkout, both services use the same runtime build settings. Rebuild the editor with `docker compose run --rm --build configurator` after source changes.

### Create or edit jobs

Here is an abbreviated first session. Use your own paths within the selected host tree.

```text
 BACKUPEVERYTHING  /  Configuration Editor
 Configuration  /config/config.yaml
 Project        backup-everything
 Backend        Docker / legacy
 Backup jobs    0 configured / 0 enabled
 Status         No unsaved changes
 Validation     New draft

 MAIN MENU
   1. General settings
   2. Scheduler settings
   3. Logging settings
   4. MQTT settings
   5. Default job settings
   6. Manage backup jobs
   7. Validate configuration
   8. Preview configuration and changes
   9. Save configuration
  10. SSH Connections
   0. Exit
Select an option > 6
Job number or action > a

 CREATE BACKUP JOB / Step 1 of 5 - Job name
Unique job name > documents
Schedule type > 7
Time (HH:MM) > 03:00
[SUCCESS] Schedule configured in draft. Daily at 03:00 (0 3 * * *)
First source file or directory > /srv/documents
Another source path, e to edit, Enter to finish >
Mirror destination > /mnt/backup/documents
Add job to draft? (y / a advanced / :b back / n cancel) > y
[SUCCESS] Job 'documents' added to the draft.
```

- Enter a source per line, then press Enter on a blank line. The schedule menu also covers minute and hour intervals, weekly and monthly schedules and custom five-field cron. Steps restart at calendar boundaries. Check the timezone under **General settings**.
- Choose `a` at review for advanced settings. In an existing deployment choose **6** and a job number. Edit protected sources, mirror creation (`15`), exclusions, sync and deletion, archives, local or SSH copies, mount guards and commands. Prepare missing directories or explicitly enable `force` on each supported destination. The editor creates no backup directories. Use `c` in the job list to clone into a separate mirror. A clone starts disabled and needs disjoint write paths even while disabled. Review inherited archive and copy destinations. Use `m` to move a job.
- Press Enter to keep a value. `0` accepts a section and goes back, `:b` goes back, `:c` cancels the current section or wizard. Use `:u` to unset optional fields and `:i` to inherit. Double a leading colon to enter a literal token, for example `::c`. In a list, enter a number to edit, `a` to add, `m` to move and `r` to remove. `x` writes an empty list where allowed.
- **5** changes global job defaults. Nested maps merge field by field. Editing an inherited list replaces the whole list for that job. For instance, `exclude: []` clears all exclusions while `:i` restores inheritance. Review the origin labels and effective configuration when changing defaults.
- At a command prompt use `:m` for multiline input. End with `:end` alone, use `::end` for a literal terminator and add a final blank line for a trailing newline. Commands are stored literally and run later with the backup service's privileges. Configure MQTT credentials separately. Enter only variable names or file paths. The editor never reads referenced MQTT secrets, runs hooks or contacts the broker. SSH access occurs only during setup, connection tests and managed destination checks.
- Return to the main menu. **7** checks the draft with the engine schema, timezone data, path conflict rules and Supercronic. **8** shows changes, effective settings or job summaries. Raw YAML can expose commands and requires confirmation. **9** validates again and asks before writing. **0** offers to save, discard or return if you have unsaved changes. You can still edit YAML manually.

### Save and apply

With the default Compose mounts, `/config/config.yaml` in the editor is **`config.yaml` next to the Compose file on the host**. After **9**, confirm with `y`. Wait for `[SUCCESS] Configuration saved to /config/config.yaml`. Validation alone leaves the draft in memory. If saving fails, **8 → 1** lets you review the raw draft before leaving. It may contain sensitive commands. Discarding the draft or removing the container loses unsaved changes.

Choose a trusted, writable configuration directory. The editor needs the whole directory for locking, private temporary files, backups and atomic replacement. The default bind exposes neighboring files including `.env` and Compose YAML. The editor leaves them alone, but the bind gives access to them. Keep personal SSH keys elsewhere. Managed keys live under the shared `data/ssh` directory. The backup service only needs a read-only file bind.

**WSL and dedicated configuration directories.** Some Windows drives under `/mnt` report mode `0777` even for private files. The editor refuses to write the draft there. You can keep the checkout on the Windows drive. With the repository or published-image Compose file, choose an existing Linux directory for both services. For a new deployment, run these commands from the Compose directory.

```bash
export BACKUP_CONFIG_DIR="$HOME/.config/backupeverything"
mkdir -p -m 700 "$BACKUP_CONFIG_DIR"
docker compose run --rm configurator
```

In a checkout with local code changes, use `docker compose run --rm --build configurator`. The host file is now `$BACKUP_CONFIG_DIR/config.yaml`. Keep the variable exported for subsequent Compose commands or put `BACKUP_CONFIG_DIR=/home/youruser/.config/backupeverything` with your actual absolute path in the deployment's `.env`. Changing this setting does not move existing files. Copy an existing configuration securely before switching. Selective examples still use their own directory. For native use, pass `--config "$BACKUP_CONFIG_DIR/config.yaml"` explicitly.

The default Compose user is the image user (root). A new file uses mode `0600` and, as container root, the mounted directory's UID/GID. Existing files and timestamped backups retain ownership and permissions. If preservation fails, check access to the file and directory. Use the backup runtime user for SSH management. For YAML-only edits you can also run as your Linux user.

```bash
docker compose run --rm --user "$(id -u):$(id -g)" configurator
```

A changed file gets a sibling backup such as `config.yaml.bak.20261215-232000` with a suffix on collision. Keep these private and manage their retention yourself. Unchanged files are left untouched. Saving requires regular files, directory `flock`, hard links and atomic rename. Avoid symlinks, hard-linked configurations and filesystems that cannot preserve Unix permissions. Advisory locks coordinate editors sharing the directory. Other programs can ignore them. If a change is detected, reopen and reconcile your edits. On invalid YAML or unsupported tags, anchors or aliases, correct the original manually or restore a known good backup before reopening. Comments and layout can change, especially after reordering or regenerating YAML.

Docker validation cannot inspect host files in the isolated editor. A valid configuration says nothing about live mounts, permissions, free space, authentication, backup or restore success. Check the actual deployment and review a dry run, especially before enabling deletion. The editor never restarts the service. For a first installation, after saving and preparing the data paths, run this on the host.

```bash
docker compose up -d backup
```

After editing an existing deployment, **recreate the service**. An individual file bind can still point to the old inode after atomic replacement, and the scheduler uses a startup snapshot. A restart alone may miss the change. Enabled `run_on_startup` jobs may run immediately.

```bash
docker compose up -d --force-recreate backup
docker compose ps backup
docker compose logs --tail=80 backup
```

### Direct Docker and native Linux

Run one of these commands from the configuration directory. The first uses the modern image and the second uses legacy. `/config` maps to that directory, so the file and its backups outlive the container. Docker and Compose can pull a missing image according to their pull policy. The daemon needs registry access for a pull.

```bash
docker run --rm -it --log-driver none \
  -e TERM="${TERM:-xterm}" -e NO_COLOR \
  -v "$PWD:/config" -v "$PWD/data:/data" \
  --entrypoint /usr/local/bin/backup-config \
  ghcr.io/redakker/backupeverything:latest \
  --config /config/config.yaml
```

```bash
docker run --rm -it --log-driver none \
  -e TERM="${TERM:-xterm}" -e NO_COLOR \
  -v "$PWD:/config" -v "$PWD/data:/data" \
  --entrypoint /usr/local/bin/backup-config \
  ghcr.io/redakker/backupeverything:latest-legacy \
  --config /config/config.yaml
```

For native execution use the [single Bash script](backupeverything-config.sh). The default file is beside the resolved script, even from a different working directory.

```bash
./backupeverything-config.sh
bash backupeverything-config.sh
./backupeverything-config.sh --config /srv/backup/config.yaml
NO_COLOR=1 ./backupeverything-config.sh
./backupeverything-config.sh --help
```

The launcher supports Bash 4.4. Local editing needs the matching engine libraries beside the script under `scripts/lib` or from a compatible `backup` on `PATH`, Mike Farah yq v4, jq 1.6+, Supercronic, tzdata, GNU coreutils, cmp and util-linux. See [native operation](#running-directly-on-linux) for the full engine requirements. Set `HOST_ROOT=''` for direct Linux paths. Native CLI runs read the file on the next invocation. Restart a supervised scheduler to refresh its snapshot.

With just the script or missing tools, the launcher can delegate the entire session to the selected local Docker image. Like the backup service, it uses the image user (root by default) and mounts `data` under the configuration directory at `/data`. It asks before pulling a missing image. Export `BACKUP_IMAGE` or use a literal assignment in the configuration directory's `.env`. The shell wins. Use the legacy tag on Debian 9. The published default is `latest-legacy`. For complex Compose interpolation, export resolved values or invoke Compose directly. The launcher never sources `.env`. If no backend is available it exits without saving.

Use `--no-color`, `NO_COLOR` or `TERM=dumb` for plain text. Piped sessions also use plain text. Editor exits are `0` for normal exit or explicit discard, `1` for input or file failure including EOF, `2` for usage, `3` for unavailable backend, `130` for SIGINT and `143` for SIGTERM. Docker may return its own launch errors.

## Quick start

### Installation

Clone the repository on a Linux host with Docker and Compose. From the checkout, copy the minimal YAML example.

```bash
cp examples/minimal/config.yaml config.yaml
```

### Configuration

Edit `config.yaml` and set `sources`, `destination`, and `schedule`. Use paths beginning with `/` relative to the selected host root.

```yaml
jobs:
  - name: documents
    schedule: "0 * * * *"
    sources:
      - /srv/backupeverything/source
    destination: /srv/backupeverything/backups/documents
    # force: true
```

Sources must exist when the job runs. Create the destination directory ahead of time, or add `force: true` to that job to let it create the destination. Once the destination exists, the backup can create its normal file and directory structure inside it.

The default Compose file mounts the host's `/` read-write. To expose only a smaller tree, set the following in `.env`.

```dotenv
BACKUP_HOST_ROOT=/mnt
```

With this setting, the YAML path `/srv/photos` points to `/mnt/srv/photos` on the host. The YAML stays the same. Ensure the container can read the source and write to the destination.

### Starting the application

```bash
docker compose up -d --build
```

Compose mounts `config.yaml` read-only and stores state and default run logs in a named volume. The supplied job runs at minute 0 of each hour in UTC.

### Docker Engine 19.03

The legacy build targets the amd64 host running Debian 9, Linux 4.9, Docker Engine 19.03.15 (API 1.40), and Docker Compose v2.20.3. Add this setting to the `.env` next to the Compose file, including when you deploy a selective example.

```dotenv
BACKUP_BASE_IMAGE=rockylinux/rockylinux:8
```

Use Docker’s classic builder and fetch current packages for each image update. Run the container with Docker’s default seccomp profile.

```bash
DOCKER_BUILDKIT=0 docker compose build --pull --no-cache backup
docker compose up -d --no-build
```

On a modern host, omit `BACKUP_BASE_IMAGE` to use the default Debian Trixie image. See [DESIGN.md](DESIGN.md#docker-builds) for the base image and Docker CLI choices.

### Verifying the first backup

Wait for the first scheduled run or run these optional checks from the checkout.

```bash
docker compose exec backup backup --validate
docker compose exec backup backup --job documents --dry-run
docker compose exec backup backup --job documents
docker compose exec backup backup --list-jobs
docker compose logs --tail=80 backup
```

The dry run checks sources and destinations without creating anything. Look for `status=success` after a real run.

### Optional demo setup

Use the minimal YAML as shipped and create an isolated demo tree under the checkout.

```bash
demo="$PWD/demo-host/srv/backupeverything"
mkdir -p "$demo/source" "$demo/backups/documents"
printf 'Hello from the source\n' > "$demo/source/hello.txt"
realpath demo-host
```

Set `BACKUP_HOST_ROOT` to the printed path in `.env`, then start Compose. After the first backup, compare the sample with its mirror.

```bash
sudo cmp "$demo/source/hello.txt" \
  "$demo/backups/documents/srv/backupeverything/source/hello.txt"
```

### Advanced usage

Use the [practical examples](#practical-examples) for multiple jobs, archives, external and remote copies, databases, and monitoring. The examples demonstrate selective binds with read-only sources. Reserve at least 1024 MiB on the backup filesystem for the default space check.

<details>
<summary>Show the complete Compose file</summary>

```yaml
services:
  backup:
    build: &runtime
      context: .
      target: runtime
      args:
        BACKUP_BASE_IMAGE: ${BACKUP_BASE_IMAGE:-debian:trixie-slim}
    init: true
    restart: unless-stopped
    stop_grace_period: 2m
    environment:
      HOST_ROOT: /host
    volumes:
      - ./data:/data
      - type: bind
        source: "${BACKUP_HOST_ROOT:-/}"
        target: /host
        bind:
          create_host_path: false
      - type: bind
        source: "${BACKUP_CONFIG_DIR:-.}/config.yaml"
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

  configurator:
    build: *runtime
    profiles: [tools]
    entrypoint: ["/usr/local/bin/backup-config"]
    command: ["--config", "/config/config.yaml"]
    environment:
      TERM: ${TERM:-xterm}
      NO_COLOR:
      BACKUP_HOST_ROOT: "${BACKUP_HOST_ROOT:-/}"
    volumes:
      - ./data:/data
      - type: bind
        source: "${BACKUP_CONFIG_DIR:-.}"
        target: /config
        bind:
          create_host_path: false
    read_only: true
    tmpfs: [/tmp]
    security_opt: ["no-new-privileges:true"]
    cap_drop: [ALL]
    cap_add: [CHOWN, DAC_OVERRIDE, FOWNER]
    healthcheck:
      disable: true
    logging: {driver: "none"}
    stdin_open: true
    tty: true
    restart: "no"

volumes:
  state:
```

</details>

## How backups work

1. Startup validates the configuration, takes a private snapshot, generates and checks the crontab, and runs any startup jobs. Supercronic then runs in the foreground.
2. Each run locks its job and, by default, waits for the global lock. It opens a run log, records `running`, checks its primary destination, and runs any pre-commands.
3. Before synchronization the engine checks the destination again and checks all sources. Each source is synchronized to its own subtree or file. The default mirror keeps extra files.
4. The engine builds any requested archive from the job’s mirrored entries, verifies it, and attempts each copy independently. An SSH copy can also sync those entries directly with rsync.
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

Compose binds the directory selected by `BACKUP_HOST_ROOT` to `/host` in the container. Every local YAML path starts with `/` and is resolved inside that mount. The application adds its existing `HOST_ROOT=/host` prefix. With no override, paths in YAML match the host's absolute paths. For native Linux runs with `HOST_ROOT=''`, YAML paths always resolve from the host's `/`.

| Path in `config.yaml` | Host path with the default mount | Host path with `BACKUP_HOST_ROOT=/mnt` |
| --- | --- | --- |
| `/srv/photos` | `/srv/photos` | `/mnt/srv/photos` |
| `/backup/photos` | `/backup/photos` | `/mnt/backup/photos` |

This mapping also applies to configured log directories, local copies, archive directories, mount checks, and secret files. Remote SSH destinations use the remote host's paths.

The selected mount root must already exist and is writable wherever the container has permission. Use a smaller mount root to limit exposure. For separate read-only source mounts and narrowly scoped write access, use an example with explicit binds. Put each bind at `/host` plus the path used in its YAML configuration, and set `bind.create_host_path: false`. Prepare the bind roots before startup. A job with `force: true` can create its destination under an existing writable bind. [Docker bind mounts](https://docs.docker.com/engine/storage/bind-mounts/)

Recreate the service with `docker compose up -d --force-recreate backup` after changing the mount root or replacing the configuration file. A restart reloads changes written directly to the existing bind-mounted YAML file.

### External filesystems

A Docker bind can point at an ordinary directory on the system disk even if an external drive or network share was expected there. Keep `bind.create_host_path: false` for these mounts and for any bind that depends on their identity. Confirm the filesystem is mounted on the host, then place a unique marker such as `/mnt/backup-ssd/.backupeverything-drive` on that filesystem. Set `required_mount` and `sentinel` on each source, mirror, archive, or local copy that relies on it. In Docker, the engine requires the exact mountpoint to be exposed and the sentinel to match on the same visible mount. Native Linux can verify an exact mountpoint without a sentinel. A sentinel by itself is also supported and must be on the mount covering the data path. [External drive example](examples/external-drive/README.md)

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

Each directory contains a complete Compose file, config, environment example, and operating instructions. Use the sample paths or point both YAML files at your own data. Prepare the bind roots and any listed external resources before starting the examples.

| Example | What it demonstrates |
| --- | --- |
| [Simple directory](examples/minimal/README.md) | Hourly local backup and manual verification |
| [Multiple sources](examples/multiple-sources/README.md) | Two source roots and both path layouts |
| [Independent jobs](examples/multiple-jobs/README.md) | Documents every 30 minutes, application every two hours, system settings weekly |
| [Exclusions and deletion](examples/exclusions/README.md) | Source-root patterns and dry-run deletion output |
| [Compressed archives](examples/archives/README.md) | Daily tar.gz with five retained archives |
| [External drive](examples/external-drive/README.md) | Exact mount and sentinel verification, independent retention |
| [Remote SSH](examples/remote-backup/README.md) | SSH key setup, temporary tar.gz uploads with remote retention, and plain rsync |
| [Databases](examples/databases/README.md) | MariaDB, MySQL, PostgreSQL, and SQLite exports |
| [MQTT](examples/mqtt/README.md) | Optional broker authentication and status |
| [Home Assistant](examples/home-assistant/README.md) | Sensors, failure notifications, and an overdue check |
| [Homelab](examples/homelab/README.md) | Multiple schedules, hooks, mirrors, archives, drive and SSH copies, and TLS MQTT |

## Database exports and consistency

Hooks run in order inside the backup process environment using `bash -c`. They may call a client already installed in an application container using `docker exec`. For database exports, write a temporary file in the final dump's directory and rename it only if the dump succeeds. Bind that directory read-write into the exporting container and read-only into the backup container, so the engine can recheck and copy the final file. A container-internal path or Docker-managed volume is visible to the backup process only if explicitly exposed.

Keep the connection details in a private client option file, `.pgpass`, an existing local authentication mechanism, or a secret store. A relational database requires a consistent export strategy for the data being backed up. MariaDB/MySQL `--single-transaction` suits transactional tables when concurrent schema changes are avoided. Coordinate writes to nontransactional tables. `pg_dump` exports one PostgreSQL database. Capture roles and tablespaces separately with `pg_dumpall --globals-only` if they are needed. SQLite's CLI can dump or back up a database through its connection. Copying active database files can capture data and journals from different points in time.

A pre-command normally stops the job on failure. `continue_on_error: true` permits subsequent commands, records the error, and yields at best a partial result. A failed post-command yields a failed run and suppresses retention for that run. Its `continue_on_error` option permits later post-commands. Initial timeout is 300 seconds per command. Hooks receive empty stdin and can supply their own input with redirects or heredocs. When a job is interrupted, local hook processes are signaled. Commands launched through Docker or another remote service can outlive their local client, so design exports to tolerate retries. Hook text is excluded from logs and redacted in dry runs. Hook output goes directly to the run log and container logs. Avoid printing secrets or enabling shell tracing.

## SSH connections

The SSH client inside a container has its own home directory. Your host's private keys and trusted host list are unavailable there unless you explicitly share them. The editor and the backup service share the existing `./data:/data` bind. You can use [selective source and destination binds](examples/remote-backup/docker-compose.yaml) without mounting the host root or the host's `~/.ssh`.

### Set up the first backup

In this example the local process runs as **root**. On `backup.example.com` it logs in as **backupuser**, an ordinary user. Give that account a writable directory such as `/home/backupuser/backup` and access to Bash, rsync and GNU coreutils. Create the directory on the server first.

1. With the [image-only Compose file](docker-compose.image.example.yaml), run `docker compose run --rm configurator` in a terminal. No checkout is needed. You can also use [docker run -it](#direct-docker-and-native-linux). Use an image with this menu and the current editor mounts and networking. On Linux, run `HOST_ROOT='' ./backupeverything-config.sh --config /srv/backup/config.yaml` with the same user and `BACKUP_STATE_DIR` as the native backup. Install `ssh`, `ssh-keygen`, `ssh-keyscan` and `ssh-copy-id` there.
2. Select **10 SSH Connections → 2 Add SSH connection**. Enter `offsite`, `backup.example.com`, the SSH port (Enter for 22) and `backupuser`. The editor creates a dedicated ED25519 key pair without a passphrase so scheduled jobs can use it unattended.
3. **Check the SHA256 fingerprint independently.** Ask the administrator over a trusted channel or compare it on the server console. For ED25519 run `ssh-keygen -E sha256 -lf /etc/ssh/ssh_host_ed25519_key.pub`. Use the corresponding host public key file if the editor shows another algorithm. A network scan alone cannot prove identity. Confirm only an exact match.
4. Review the privacy notice and confirm installation. `ssh-copy-id` installs the public key for `backupuser`. The standard SSH client may ask for that user's password once, directly in the terminal. BackupEverything never reads or logs it. Neither the script nor the container stores it. If password login is unavailable, ask the server administrator to authorize `data/ssh/offsite/id_ed25519.pub`, then retry with the same name.
5. The editor verifies passwordless login before adding the connection to the draft. Choose **0 → 6 Manage backup jobs**, create or select a job, then **11 Local and SSH copies → a → 2**. Name the copy, select `offsite` and enter `/home/backupuser/backup`. You can create a connection here too. In an existing SSH copy use **8 Select SSH connection**. Going back checks that the directory is writable and searchable without creating it.
6. Return to the main menu, choose **9 Save configuration** and confirm. For a running Compose service use `docker compose up -d --force-recreate backup` to refresh its snapshot. Restart a native scheduler through its supervisor.

The resulting configuration can look like this. The local source and mirror must already exist here.

```yaml
ssh_connections:
  offsite:
    host: backup.example.com
    port: 22
    username: backupuser

jobs:
  - name: documents
    schedule: "0 3 * * *"
    sources: [/srv/documents]
    destination: /mnt/backup/documents
    # SSH key authentication is required. Use SSH Connections > Add SSH connection first.
    # The editor installs and verifies the key. Credentials stay in data/ssh, never the password.
    copies:
      - name: nightly
        connection: offsite
        destination: /home/backupuser/backup
        retention_count: 14
```

Reuse `connection: offsite` across jobs with separate, non-overlapping remote directories. Leave out `connection` for existing `backup@vault:/srv/archives/photos` destinations. They still use the runtime's OpenSSH configuration, aliases and credentials. Enter that full string at the connection selector to keep using legacy syntax. Managed connections ignore unrelated SSH configuration and agents. Only local interactive setup installs keys. MQTT publishes status and monitoring data and has no configuration or SSH management commands.

### Protect, test or remove a connection

- **Storage.** Docker uses `./data/ssh/offsite/` beside the Compose file, even with a separate `BACKUP_CONFIG_DIR`. , `%` and control characters because OpenSSH or the installer can interpret them. Keep these directories private (0700), owned by the runtime user and outside all backup paths. Protect `id_ed25519` (0600), `id_ed25519.pub` and `known_hosts`. Never include the private key in unencrypted or publicly accessible backups. Keep the data bind across upgrades. Deleting it loses the local credentials and may require setting up the connections again. Configuration backups contain no keys.
- **Test.** Under **SSH Connections**, **1** lists entries offline and **3** tests the selected key and host without a password prompt. Check the user, port, ownership, file modes and remote `authorized_keys` on authentication failure. If the host key changes, stop and verify the new identity independently before setting up a replacement connection. Never disable strict checking. For a directory error, check the exact absolute path, symlinks, write permission and search permission on each parent directory.
- **Remove.** First remove all references, including defaults and disabled jobs. Choose **4 Remove SSH connection**, confirm and save. This deletes only the local entry and its three managed files. To revoke access, identify the public key before removal and have its line removed from the remote user's `~/.ssh/authorized_keys`. Cancelling or discarding edits cannot undo a remote installation. Generated files and approved trust remain available for retry under the same name.

## Archives, copies and retention

Every job updates a local mirror first. The SSH copy above needs no `archive` block or `force` setting. See the [remote example](examples/remote-backup/README.md) for a deployment with selective mounts.

- **`compress: true` (default)** uploads a verified tar.gz. The example keeps the newest 14 archives on the server. The engine uses a private directory under the container’s `/tmp` and removes it after copying, including on failure or a handled interruption. Native runs use `TMPDIR` or `/tmp`. Allow enough free space for one complete archive. Multiple compressed copies share it.
- **`compress: false`** runs rsync over SSH for each mirrored source. It preserves the mirror layout, exclusions and metadata settings. For example, with `preserve_path: false`, the source `/srv/docker` appears at `<remote-directory>/docker/`. Plain copies ignore `retention_count`. By default extra files stay in place. **`sync.delete: true` can delete remote files** within each directory source’s subtree. Dry runs skip SSH and cannot preview those deletions. A failed transfer can leave individual files updated or deleted.

**Upgrading an SSH job** — If you relied on the implicit local archive directory, set `archive.enabled: true` and specify its path in `archive.directory` to continue keeping local history. Without that path an SSH job leaves old local archives untouched and skips new ones, even with inherited archiving enabled. An explicitly enabled local archive is reused for compressed copies. Jobs without SSH still default to `<destination>.archives/<job-name>` when archiving is enabled.

An archive contains only the job’s mirrored entries, with relative paths or basenames according to the mirror layout. A name such as `documents_2026-11-29_03-00-00_1795917600000000000_6ec7d9a21528.tar.gz` includes local wall time, epoch nanoseconds, and a random suffix. The engine writes a private `.partial` file beside the final archive, checks the gzip stream and tar structure, then renames it. Size and duration are logged and reported even for temporary archives.

Local archive copies verify the bytes before final rename. SSH copies require strict host key verification, public key authentication, rsync, Bash, and GNU coreutils on the server. Set the port on a named connection or use an SSH alias with legacy syntax. Configured remote paths are absolute and restricted to letters, digits, dot, underscore, hyphen and slash. The engine checks remote free space and inodes with GNU `df`. An unreliable free byte count fails the preflight. For compressed transfers it uploads to a distinct temporary path and confirms the SHA-256 digest before final rename. Previous completed archives survive connection and transfer failures. A forced shutdown or an unreachable server during cleanup can leave temporary files for inspection.

Each archive directory or compressed copy destination keeps the newest `retention_count` completed files for that job. Defaults are five at each location, and zero keeps all completed archives. A location is pruned only after a new archive has been verified there and required post-commands have passed. Other jobs' files, temporary files, symlinks, and names outside the engine's exact filename format are ignored. Retention uses the embedded epoch timestamp for ordering across local timezone changes. Archive history can include a verified primary archive from a run whose copy or post-command later failed. Mirrors keep the latest copied tree and provide no version retention.

Before any transfer the engine checks mounts and free space, including inodes when the filesystem reports them. `min_free_space_mb` uses MiB. Archive copy preflight requires space for both the reserve and the completed archive bytes. For mirrors, plain SSH copies and compression the free-space check is a starting threshold. Temporary compression uses `sync.min_free_space_mb`. Changed file sizes, compression ratios, quotas, and concurrent writers can still cause an out-of-space failure. Existing history is preserved during space failures. A copy failure is independent of other copies and yields a partial run if the primary operations succeed.

## Configuration reference

Use one YAML document. Missing required fields, unknown fields, duplicate keys, invalid types, overlapping write paths, and unsafe source-to-destination combinations cause validation to fail. Job names and project names are case-sensitive. The tables show the built-in defaults. When a job omits an inheritable field, it uses the value from `defaults` if one is set. See [config.example.yaml](config.example.yaml) for a complete configuration.

### Global settings

| Field | Type and default | When to set it and what happens |
| --- | --- | --- |
| `name` | String, `backup-everything` | The editor and status reports show this project name. For example, `name: homelab` sets the default MQTT prefix to `/backup/homelab`. |
| `timezone` | String, process `TZ` or `UTC` | Use an IANA timezone such as `Europe/Budapest` to make `0 3 * * *` run at 03:00 Budapest local time. Logs and status timestamps use the same zone. If omitted, the service uses `TZ` when set and UTC otherwise. |
| `ssh_connections` | Optional mapping | Each unique name needs `host` and `username`. `port` is 1–65535, default `22`. Use 1–63 ASCII letters, digits, underscores or hyphens, beginning with a letter or digit. |
| `scheduler.parallel_jobs` | Boolean, `false` | Set `true` when separately invoked jobs on independent disks can run at the same time. By default they wait for one another, which can help limit disk contention. `--all` and startup still run jobs in order. |
| `logging.directory` | Absolute host path, unset | Use `/srv/backup-logs` if a host log collector needs direct access. The directory must already exist, be writable, and be separate from backup data. If omitted, run logs go to `BACKUP_STATE_DIR/logs`. |
| `logging.retention_days` | Integer 0–36500, `10` | Set `14` to keep two weeks of run logs for troubleshooting. Cleanup uses file age in 24-hour days. The default is 10 days, and `0` disables application log cleanup. |
| `logging.level` | String, `info` | Use `debug` to see lock-wait messages or `warn` to show only warnings and errors from the application. The default `info` also shows routine progress. `error` limits application messages to errors. Levels are case-insensitive, and command output is captured at every level. |
| `defaults` | Mapping, optional | Set `defaults.sync.min_free_space_mb` to `2048` to share a 2 GiB reserve across jobs. A job that sets only `sync.delete` still inherits the reserve. Nested mappings merge recursively, and explicit lists replace inherited lists. Use `exclude: []` in a job to clear inherited exclusions. Without `defaults`, each job starts from the built-in settings. |
| `jobs` | Nonempty list, required | Define separate jobs for hourly documents and weekly photos when their schedules or destinations differ. Each gets its own run history. The config is invalid without at least one job. |

### Job and source fields

| Field | Type and default | When to set it and what happens |
| --- | --- | --- |
| `name` | String, required | Use `documents` to select the job with `backup --job documents` and find it in run logs and status reports. Names must be unique and use 1–63 ASCII letters, digits, underscores, or hyphens, beginning with a letter or digit. |
| `schedule` | String, required | Use `"0 3 * * *"` for a daily backup at 03:00 in the configured timezone. Use a quoted five-field cron expression even for a disabled job. |
| `sources` | Nonempty list, required | Use `[/srv/photos, /srv/export.sql]` to mirror a directory and an individual file in one run. A missing required source stops the run before synchronization starts. |
| `sources[].path` | Absolute host path, required in a source mapping | Use `path: /mnt/input-drive/reports` to attach `required_mount` and `sentinel` to this source. For a regular source with no extra options, put the absolute path directly in the list. |
| `destination` | Absolute host path, required | Set `/srv/backup/photos` to give the photo job its own writable mirror root and keep it separate from other jobs and sources. |
| `force` | Boolean, `false` | Set `true` to let a new job create a missing mirror directory inside an existing writable bind. By default the run fails if the mirror root is missing. Existing roots can receive files and subdirectories either way. |
| `enabled` | Boolean, `true` | Set `false` while setting up a job's destination. It stays in the config, is excluded from scheduled, startup, and `--all` runs, and a direct invocation is skipped. By default the job is enabled. |
| `preserve_path` | Boolean, `true` | Set `false` for a shorter layout such as `<destination>/photos` for `/srv/photos`. Basenames must be unique within the job. The default keeps the original path as `<destination>/srv/photos`. |
| `run_on_startup` | Boolean, `false` | Set `true` when you want an enabled job to run immediately after deployment or any service restart, before the scheduler starts. By default, startup triggers no run and the job waits for its cron schedule or a manual invocation. |
| `exclude` | List of strings, `[]` | Use `["/cache/***", "*.tmp"]` to skip each directory source's root cache and temporary files. Patterns apply only to directory sources. With an empty list, no exclusion patterns are applied. |
| `pre_commands` | List, `[]` | Use a pre-command such as `docker exec app export-data` to generate a fresh database dump before the mirror copies it. With an empty list, the backup uses the source data already present. See [database export examples](examples/databases/README.md). |
| `post_commands` | List, `[]` | Use a post-command such as `/usr/local/bin/check-backup` to run a site-specific check after the mirror and primary archive succeed. A failed post-command fails the run and skips archive pruning. With an empty list there is no custom follow-up. |
| `pre_commands[].command`, `post_commands[].command` | Nonempty string, required in a hook mapping | Use a mapping such as `{command: "docker exec app export-data", timeout_seconds: 900}` when the export needs a custom timeout. A plain command string uses the default hook settings. Commands run in the backup process environment using `bash -c`. |
| `pre_commands[].timeout_seconds`, `post_commands[].timeout_seconds` | Integer 1–86400, `300` | Set `900` for an export that can take up to 15 minutes. An omitted timeout gives the command five minutes. Exceeding the limit is a hook failure. |
| `pre_commands[].continue_on_error`, `post_commands[].continue_on_error` | Boolean, `false` | Set `true` for an optional pre-command, such as a diagnostic collection step, so the backup can proceed with a recorded error and finish at best `partial`. A failed post-command can let later hooks run with this setting, and the run still fails. By default the hook sequence stops at the failure. |
| `required_mount`, `sentinel` | Optional path and mapping | At job level, these protect the mirror destination. For a job with its source and archive on separate external disks, set each guard on the source mapping and `archive` respectively. The same fields apply to local copies. See the mount fields below. |
| `sync`, `archive` | Mappings, optional | Use `sync` to tune mirror behavior or `archive` to keep historical snapshots. If omitted, the job uses its inherited or built-in settings. Nested settings can be overridden one field at a time. |
| `copies` | List, `[]` | Add a local archive copy or an SSH destination. Only local copies require `archive.enabled: true`. Each SSH copy chooses its own transfer mode. |

### Synchronization, archive and copy fields

| Field | Type and default | When to set it and what happens |
| --- | --- | --- |
| `sync.delete` | Boolean, `false` | Set `true` to remove files missing from a source within its mirror subtree and its plain SSH copies. Extra files stay by default. `--dry-run` previews local deletions only. |
| `sync.min_free_space_mb` | Integer 0–1000000000, `1024` | Set `2048` to require at least 2 GiB free before starting a mirror update. The default requires 1024 MiB. `0` removes the minimum byte reserve and still checks for free inodes where reported. |
| `sync.hardlinks` | Boolean, `false` | Set `true` when a source stores several names for the same file inode and you want them to remain hardlinked in the mirror. This works within each directory transfer. With the default `false`, rsync can copy those names as separate files. |
| `sync.acls` | Boolean, `false` | Set `true` to preserve named-user or group access rules for a shared directory. Rsync and archive creation include ACLs when enabled. The default preserves ordinary mode bits through rsync without copying extended ACLs from the source. |
| `sync.xattrs` | Boolean, `false` | Set `true` when software stores metadata in extended attributes such as `user.comment`. Rsync and archive creation include xattrs when enabled, subject to filesystem support and permissions. By default rsync skips copying source xattrs. |
| `archive.enabled` | Boolean, `false` | Enable local archive history. Jobs with SSH copies also need an explicit `archive.directory` to retain the archive locally. SSH compression works independently. |
| `archive.directory` | Absolute host path, optional | Choose a writable location outside the mirror and sources, e.g. `/srv/archives/photos`. If omitted, jobs with SSH copies skip local archive storage. Other jobs with archiving enabled use `<destination>.archives/<job-name>`. |
| `archive.force` | Boolean, `false` | Set `true` to initialize a new archive directory on a prepared writable filesystem. Mount and sentinel checks still apply. By default a missing archive directory causes archive creation to fail. |
| `archive.format` | String, `tar.gz` | Specify `tar.gz` if you want to make the restore format explicit in the job. It is the only supported value, and omitting it produces the same gzip-compressed tar archive. |
| `archive.retention_count` | Integer 0–100000, `5` | Set `7` on a daily job to keep seven completed primary archives after successful pruning. This is a count of archives, so missed runs can span more calendar days. The default keeps five and `0` keeps all. |
| `archive.min_free_space_mb` | Integer 0–1000000000, effective sync reserve | Set `4096` to require at least 4 GiB free on the archive volume before compression starts. Omit it to use the job's effective `sync.min_free_space_mb`. |
| `copies[].name` | String, required per copy | Use `offsite` to identify the remote copy in status reports and errors. Names follow the job name syntax and must be unique within the job. |
| `copies[].connection` | Optional string | Reference an existing SSH connection. Supply only the absolute remote path in `destination` with this field. |
| `copies[].destination` | String, required per copy | Use `/mnt/backup-ssd/photos` for a second local disk or `backup@vault:/srv/archives/photos` for a remote SSH copy. Each copy needs its own destination. |
| `copies[].compress` | Boolean, `true`, SSH only | Upload a verified tar.gz by default. Set `false` to send the mirror entries with rsync. |
| `copies[].force` | Boolean, `false` | Set `true` to let the backup create a missing directory on a prepared local copy disk. By default a missing local directory makes that copy fail. For SSH copies, leave this field out and create the directory on the remote host. |
| `copies[].retention_count` | Integer 0–100000, `5` | Per destination, keep the newest completed archives. Set `14` for fourteen versions or `0` for all. Plain rsync ignores this setting. |
| `copies[].min_free_space_mb` | Integer 0–1000000000, effective sync reserve | Set `2048` to require 2 GiB free before each plain rsync transfer. Archive copies require the reserve plus the new archive’s size. |
| `copies[].connect_timeout_seconds` | Integer 1–300, `10` | For SSH, set `30` if an offsite connection over a slow link needs more time to establish. By default SSH allows 10 seconds for connection setup. |
| `copies[].transfer_timeout_seconds` | Integer 1–86400, `3600` | For SSH, set `7200` when a large archive may take up to two hours to upload. By default there is a one-hour limit applied separately to each upload, per-source rsync, remote preflight, verification, and retention operation. |
| `required_mount` | Absolute host path, unset | Set `/mnt/backup-ssd` when a local copy must land on the SSD mounted there. The run rejects the path if the expected exact mountpoint is unavailable. Under Docker, also configure a sentinel. With this field omitted, the engine still checks mount coverage, and a configured sentinel can still verify the filesystem. |
| `sentinel.path`, `sentinel.value` | Absolute host file and nonempty string, both required when `sentinel` is set | Use `sentinel: {path: /mnt/backup-ssd/.volume-id, value: ssd-01}` to identify the intended disk. The regular file must be on the same mount, outside writable backup directories, and contain the expected value with an optional final newline. Without it, native Linux can still verify an exact `required_mount`, and Docker rejects an explicit `required_mount` without a sentinel. |

If both mount guards are omitted, an ordinary directory on the system disk can pass the usual filesystem checks even when the external drive is unplugged.

Local data paths are absolute within the mounted tree, reject dot segments, and support spaces. The engine normalizes repeated and trailing slashes. The filesystem root is unavailable as a data path. Local destinations must exist unless their own settings allow creation. Source files and directories must exist before synchronization. Write roots must be disjoint even for disabled jobs. Sources can be shared across jobs when neither job writes over them.

### MQTT fields

| Field | Type and default | When to set it and what happens |
| --- | --- | --- |
| `mqtt.enabled` | Boolean, `false` | Set `true` to send backup status to a dashboard such as Home Assistant. By default, status is recorded locally and the service sends no MQTT messages. |
| `mqtt.host` | String, required if enabled | Use `mqtt.example.net` or the broker's IP address to choose where to send reports. The field can be omitted while MQTT is disabled. |
| `mqtt.port` | Integer 1–65535, `1883` or TLS `8883` | Set `2883` if a local broker listens on that port. If omitted, the service uses 1883 for plaintext or 8883 for TLS. Port 8883 requires `mqtt.tls.enabled: true`. |
| `mqtt.topic` | String, `/backup/<name>` | Use a nonempty prefix such as `backup/homelab` without MQTT wildcards or a trailing slash. If both `name` and `mqtt.topic` are omitted, the prefix remains `/backup/docker-backup` to preserve existing subscriptions. |
| `mqtt.retain` | Boolean, `true` | Leave this enabled so a dashboard that reconnects can immediately get the last published job and aggregate reports. Set `false` for live-only updates. This stops marking new reports as retained and leaves any previously retained messages on the broker. |
| `mqtt.qos` | Integer 0–2, `1` | The default `1` requests at-least-once delivery for status reports, so duplicates are possible. Use `0` for a test dashboard that can tolerate missed updates, or `2` to request exactly-once MQTT delivery at this hop with more protocol exchanges. |
| `mqtt.username_env`, `mqtt.password_env` | Environment variable names, unset | Use `BACKUP_MQTT_USERNAME` and `BACKUP_MQTT_PASSWORD` if your deployment supplies credentials through the process environment. The fields name the variables. If neither source for a credential is configured, it is omitted from the connection. A password requires a username. |
| `mqtt.username_file`, `mqtt.password_file` | Absolute host paths, unset | Use files such as `/srv/backupeverything/secrets/mqtt-user` and `/srv/backupeverything/secrets/mqtt-password` when credentials are mounted as private single-line files. Choose at most one source per credential. If neither a file nor a variable is configured for a credential, it is omitted from the connection. |
| `mqtt.timeout_seconds` | Integer 1–60, `5` | Set `10` if a slow broker needs more time to acknowledge a report. A normal publish attempt has five seconds by default. Duplicate-run events use at most two seconds. |
| `mqtt.attempts` | Integer 1–5, `2` | Set `3` to give normal status reports more chances on an intermittent link. The default allows two attempts per report. Duplicate-run events are attempted once. |
| `mqtt.tls.enabled` | Boolean, `false` | Set `true` for a TLS listener to encrypt reports and credentials and verify the broker's identity. With the default `false`, the MQTT connection is plaintext. |
| `mqtt.tls.ca_file` | Absolute host path, unset | Use a PEM bundle such as `/srv/backupeverything/secrets/broker-ca.pem` if your broker uses a private CA. This requires TLS. If omitted, TLS uses the system trust store. |

### Environment variables

| Variable | Default | When to set it and what happens |
| --- | --- | --- |
| `HOST_ROOT` | `/host` | Set `HOST_ROOT=''` for a direct Linux run so `/srv/photos` points to the host's `/srv/photos`. By default the process resolves that YAML path under `/host`. |
| `BACKUP_HOST_ROOT` | `/` | Set `BACKUP_HOST_ROOT=/mnt` in Compose's `.env` to expose only that existing host tree. Then `/srv/photos` in YAML resolves to `/mnt/srv/photos` on the host. If omitted, the default Compose file exposes the host's `/`. |
| `BACKUP_CONFIG_DIR` | `.` | Existing host directory for `config.yaml` and its editor backups in the main local-build and published-image Compose files. |
| `BACKUP_IMAGE` | `ghcr.io/redakker/backupeverything:latest-legacy` | Set in `.env` for the image-based Compose file to select a published tag or digest. |
| `BACKUP_CONFIG` | `/app/config.yaml` | Set `BACKUP_CONFIG="$PWD/config.yaml"` when running directly on Linux with the config in your checkout. The default is the container's config path. CLI `--config` overrides it. |
| `BACKUP_STATE_DIR` | `/app/state` | Set `BACKUP_STATE_DIR="$HOME/.local/state/backupeverything/state"` for a native run to keep locks, reports, and default run logs under the backup user's home directory. The backup user must own this path. Compose mounts the named state volume at the default path. |
| `BACKUP_RUN_DIR` | `/app/run` | Set `BACKUP_RUN_DIR="$HOME/.local/state/backupeverything/run"` for a native scheduler that needs a private writable location for its snapshot, crontab, PID, and scheduler lock. Keep it separate from `BACKUP_STATE_DIR`. The service normally uses `/app/run`. |
| `TZ` | `UTC` if missing | Set `TZ=Europe/Budapest` in the process environment when that should be the deployment's fallback timezone. A configured YAML `timezone` takes precedence. If both are omitted, the schedule and timestamps use UTC. |
| Names specified by `mqtt.*_env` | Unset | Supply single-line credentials such as `BACKUP_MQTT_USERNAME` and `BACKUP_MQTT_PASSWORD` when the YAML refers to those names. A configured variable that is missing or empty causes MQTT publication to fail. |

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

Use `backup --help` and `backup --version` for CLI details. `--validate` checks the YAML and all schedules. Mounts, live source and destination availability, and free space are checked during a run or dry run. Use `docker compose exec` on a running service so manual runs and listings use its validated snapshot. With the scheduler stopped, `docker compose run --rm` starts a fresh container and loads the current configuration. `--all` runs enabled jobs in order and continues after errors.

| Code | Meaning |
| --- | --- |
| 0 | All attempted operations succeeded or there were zero enabled jobs in `--all`. |
| 1 | Required operation failed. |
| 2 | Invalid configuration, argument, dependency or runtime setup. |
| 3 | Primary backup completed with a continued pre-command error, copy error, or retention error. |
| 4 | Manual invocation skipped because a job was disabled, running or queued. |
| 130 / 143 | Direct interruption by SIGINT / SIGTERM. |

`--all` prioritizes 1, then 2, then 3, then 4. Scheduled duplicates are logged and exit zero to avoid a scheduler error for an intentional skip. Dry runs use rsync's native dry run when the destination parent exists. They show validated paths and redacted effective config, itemized changes, planned archives, copy destinations, and local retention candidates. Hooks, MQTT, and normal run logs and state updates are bypassed. If a parent is absent or a skipped pre-command normally generates the source, estimates can be incomplete. Remote checks and retention are deferred. Dry runs use no execution lock and may observe a mirror while a real run changes it.

For a deployment built from a checkout, run `docker compose up -d --build` after updating the source. For a deployment using a published image, follow the [image update steps](#deploy-from-a-published-image). Startup validates the configuration. Use the manual commands above to inspect a run or diagnose a problem. Keep the same Compose project, named state volume, and host binds when recreating the container. `docker compose down` keeps the named state volume. Adding `-v` removes it and its job history. Backups and logs in host binds survive container removal and recreation.

## Logs and container health

Each run writes a private `<job>_<run-id>.log` in `BACKUP_STATE_DIR/logs` by default, or in your existing `logging.directory`. The process also sends events and command output to the container logging driver. Logs include local time with offset, severity, job, operation, and error code where applicable. Log cleanup runs daily at midnight independently of backups. It uses file modification time and skips active locked logs, symlinks, and filenames outside the service's run format. Compose rotates its own JSON logs at 10 MB with three files separately from application cleanup.

The healthcheck verifies the scheduler process, its configuration snapshot and crontab, and state directories. Use `docker compose ps` to see container health and `docker compose exec backup backup --list-jobs` to see backup outcomes. An initialized scheduler remains healthy when a job fails.

## Persistent statistics

Compose creates `./data` beside the Compose file and mounts it at `/data`. This small writable bind is the only automatically created host directory. Keep it private, outside backup paths and separate for each instance. For a direct Docker deployment add `-v "$PWD/data:/data"`. Native Linux runs with an empty `HOST_ROOT` use `BACKUP_STATE_DIR/data`.

- `data/statistics.json` holds UTC timestamps, execution counts and the last result per configured job, even with MQTT off. The scheduler initializes it on startup. A real CLI run can also initialize it. Skips and previews leave it alone. Partial and interrupted runs count as failures. Renaming a job starts new counters.
- `data/statistics.lock` serializes updates. If persistence fails, check permissions and space. The backup result still stands. Invalid JSON or an incompatible schema, including after rollback, is preserved as `statistics.json.old`, then `statistics.json.1.old`, etc. No migration or automatic archive removal takes place.
- The named state volume still holds job reports, execution locks and default logs. To reset counters, run the following from the deployment directory.

```bash
docker compose stop
rm -f ./data/statistics.json
docker compose up -d
```

Startup recreates the file. Removing the whole directory while stopped also loses archived statistics, schedule deadlines and the registry used to clear obsolete retained MQTT topics. See the [monitoring guide](README.homeassistant.md) before removing it.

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
    {"code": "MOUNT_NOT_AVAILABLE", "stage": "copies/external", "message": "MOUNT_NOT_AVAILABLE"}
  ],
  "copies": [{"name": "external", "status": "failed"}]
}
```

The status values are `running` after locks and logging initialize, `success` after every required operation succeeds, `partial` after a successful primary backup with a continued pre-command, copy or retention error, and `failed` when a required operation fails. `skipped` reports a duplicate attempt on its event topic and leaves the retained job status intact. Explicitly invoking a disabled job produces a CLI skip. Copy entries report `success`, `failed`, or `retention_failed`. Missing metrics use JSON null. Free space measures the primary filesystem at preflight. Archive duration measures archive preparation and verification. Only complete success advances `last_success_at`.

The aggregate is `running` if any job is running, otherwise `failed` if any latest run failed, `partial` if any was partial, and `success` if all enabled jobs have succeeded. Other service states are `pending`. Jobs with no record appear as `never_run`. Status and the last successful timestamp are persisted in the state volume. Reports reflect job outcomes and can be stale if the broker was offline or the container was interrupted. The original reports use short-lived sessions without Last Will. Use the optional heartbeat for availability.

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

For automatic setup use the [Discovery guide, dashboards and alerts](README.homeassistant.md). In the editor choose **4 → MQTT settings**. With a working MQTT configuration, set `mqtt.monitoring.enabled: true` and give `mqtt.monitoring.instance_id` a unique, stable job-style identifier. The scheduler publishes read-only snapshots under `backupeverything/v1/<instance_id>` and a live heartbeat every `mqtt.monitoring.heartbeat_interval` seconds (10–3600, default 60). Set `mqtt.homeassistant.enabled: true` to register entities under `mqtt.homeassistant.discovery_prefix` (default `homeassistant`). Both features default to off. Invalid optional settings produce warnings. The original notification topics remain available with error codes in place of detailed messages.

### Manual alternative

Connect Home Assistant's MQTT integration to the same broker, then merge the [sensor and automation example](examples/home-assistant/home-assistant.yaml) as described in the [deployment example](examples/home-assistant/README.md). If your current config includes an automation file, append the automation list entries there. Match topics to the project's `mqtt.topic` and check entity IDs in **Developer Tools → States**. [Home Assistant MQTT setup](https://www.home-assistant.io/integrations/mqtt/) · [MQTT sensor configuration](https://www.home-assistant.io/integrations/sensor.mqtt/)

The example shows the job status, last success, last execution, duration, archive size, free space, errors, and aggregate. It raises a notification for failed and partial runs with tailored messages for space, mount and SSH errors. A separate check flags a daily job after 26 hours without a complete success. Adjust that interval to your schedule and recovery window, and repeat the sensors and automation definitions for other jobs as needed. [Home Assistant MQTT trigger data](https://www.home-assistant.io/docs/automation/trigger-data/)

## Restoring backups

Create a separate restore directory, compare the restored data and permissions, then decide when to put it back in service. Restoring to a live path can overwrite existing files. Stop or quiesce the relevant application as appropriate before switching data. Use the reduced privileges appropriate for inspection and obtain the required identity and filesystem permissions for a final restore.

### Mirror

These commands restore one file and then an entire directory from the optional quick-start demo.

```bash
restore_dir=$(mktemp -d)
mirror="$PWD/demo-host/srv/backupeverything/backups/documents/srv/backupeverything/source"
mkdir -p "$restore_dir/file" "$restore_dir/tree"
sudo cp --preserve=timestamps -- "$mirror/hello.txt" "$restore_dir/file/"
sudo rsync -a --numeric-ids -- "$mirror/" "$restore_dir/tree/"
sudo cmp -- "$restore_dir/file/hello.txt" "$restore_dir/tree/hello.txt"
```

With basename layout, a single directory source appears at `<destination>/<basename>`. For production restores add the appropriate rsync ACL, xattr, and hardlink flags if these were preserved by the backup job.

For a plain SSH copy, restore the selected file or subtree with rsync over SSH into an empty directory. Use the same relative path as in the local mirror and keep strict host key verification enabled.

### Local or remote archive

List available archives and choose an exact file. For remote copies, run the following in Bash from the `remote-backup` example directory. Adjust the username, address and port for `offsite`. Paste a full path returned by the first command.

```bash
remote=backupuser@backup.example.com
opts=(-F /dev/null -i /data/ssh/offsite/id_ed25519 -o Port=22 -o BatchMode=yes
      -o IdentitiesOnly=yes -o IdentityAgent=none -o StrictHostKeyChecking=yes
      -o GlobalKnownHostsFile=/dev/null -o UserKnownHostsFile=/data/ssh/offsite/known_hosts)
docker compose run --rm backup ssh "${opts[@]}" "$remote" 'find /srv/backupeverything/remote -maxdepth 1 -name "documents_*.tar.gz" -print'
read -r -p 'Remote archive path: ' remote_archive
remote_restore=$(mktemp -d)
docker compose run --rm -T -v "$remote_restore:/restore" backup \
  scp "${opts[@]}" "$remote:$remote_archive" /restore/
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
| Container fails to start | Read the output from `docker compose up`. Check that `config.yaml` and the selected `BACKUP_HOST_ROOT` exist. For selective mounts, check the exact host path for each bind. Use `docker compose logs backup` and optional `backup --validate` to diagnose `CONFIG_INVALID`. |
| Invalid cron or job absent | Inspect the job's `schedule` and enabled flag with `--list-jobs`. Quotes and five fields are required for ordinary YAML cron strings. Check the timezone and restart after validation. The active crontab is at `/app/run/crontab`. |
| `SOURCE_NOT_FOUND` | Check the original path with `ls -ld` and check its matching container path. For example, run `docker compose exec backup ls -ld /host/srv/photos`. If a hook generates a dump, inspect its exit and output. |
| `DESTINATION_NOT_FOUND` | Create the directory at the resolved host path, or set `force: true` on that specific local destination. A configured log directory must already exist. |
| `SOURCE_NOT_MOUNTED` or `DESTINATION_NOT_MOUNTED` | Inspect mount coverage at the path reported in the log. For example, run `docker compose exec backup findmnt -T /host/srv/photos`. Check the bind targets, `HOST_ROOT`, and symlinks. Recreate after fixing binds. |
| `DESTINATION_NOT_WRITABLE` | Check `findmnt` mount options, user identity, and directory ownership on the host. A mirror directory also rejects a path whose type disagrees with its source. Prepare an appropriate writable path before retrying. |
| `MOUNT_NOT_AVAILABLE` | Confirm the external drive via host `findmnt --mountpoint /mnt/backup-ssd`, verify the marker contents and exposed mount, and recreate after remount. A nested mount error requires narrower nonoverlapping paths. |
| `INSUFFICIENT_SPACE` | On the target run `df -h` and `df -i`. Increase space, choose a larger filesystem, or change the configured reserve deliberately. Earlier archives remain available. |
| `RSYNC_FAILED` | Read the transfer's exit and itemized output in the job log. Check filesystem permissions, feature support, and live changes at the source. Exit 23 and 24 require investigation and a fresh run. |
| Unexpected directory tree | Compare `sources`, `destination`, and `preserve_path` with the [mirror layout](#mirror-layout-and-exclusions). Use dry-run output and validate the new layout before removing old files. |
| `ARCHIVE_FAILED` or `ARCHIVE_VERIFICATION_FAILED` | Inspect GNU tar or gzip output, disk space, and the archive directory. Check existing completed archives using `gzip -t` and `tar -tzf`. |
| SSH authentication or host key error | Use the editor to [test the SSH connection](#ssh-connections). Check that the key belongs to the dedicated user, the private key is mode 0600, and the verified host key matches the server. |
| `REMOTE_UNREACHABLE` or `COPY_FAILED` | Confirm DNS, port, firewall, remote dependencies, permissions, and free space. Look for an SSH exit 255 or timeout, or transfer/verification output. The local mirror remains available. Check `/tmp` space for temporary compression. |
| Database hook error or timeout | Run the same command inside its application container. Check credentials, destination permissions, command availability, timeout and that the previous dump is usable. |
| Docker socket unavailable | For Docker-based hooks, check `docker compose exec backup docker version` and the optional socket bind and user access. File-only jobs use normal filesystem access. |
| MQTT authentication or broker failure | Subscribe with a test account from the same network. Confirm broker address, CA, username, credential source, topic ACL and port. The job log warns on publish failure. |
| Home Assistant sensor missing or stale | Use Developer Tools to check entity IDs and listen for the full topic. Verify MQTT integration setup, topic prefix, broker retention, and latest successful job time. |
| `JOB_ALREADY_RUNNING` | Check the previous job log and wait for the current or queued invocation. Locks release when their owning processes finish. Preserve lock files while any instance might be active. |
| Old archives stay | Confirm a verified new archive finished at the affected destination, post-commands succeeded, retention is positive, and names match the current job's format. Check permission for removal and `RETENTION_FAILED`. |
| Old logs stay | Check `logging.retention_days`, the daily cleanup schedule, the log mount's writability, and file modification times. Active logs and unrelated files are kept. |

## Security and limitations

**Use this application at your own risk.** The creator accepts no liability for any data loss arising from its use.

- Restrict write access to destination roots, log directories, state, the configuration file, and any trusted hook code. The engine rejects obvious path and mount conflicts, but safe operation assumes an administrator controls these roots and their mounts throughout each run.
- The default `BACKUP_HOST_ROOT=/` makes the host filesystem available to the container as a writable bind. Limit exposure with a narrower root or use explicit read-only source mounts with writable destination binds. The backup job only traverses the sources listed in its configuration.
- Keep the Docker socket outside the mounted tree when it is unnecessary. The default Compose file has no direct socket bind, but a full host bind can expose a host socket under the mounted tree.
- Keep SSH keys dedicated to backup, verify host keys independently, and grant the remote user only its backup directory and necessary commands. Protect broker credentials, exports, archives and logs. Tar.gz compression provides no encryption at rest.
- Mirrors are in-place synchronizations, with file-level replacement and no shared point-in-time snapshot. Quiesce applications, export through supported clients, or make a filesystem snapshot available as a source when consistency is required.
- External identity checks apply to the mount seen by the container. Keep a sentinel unique to the underlying drive. Archive and log names must remain in their normal format for automatic pruning.
- Backup activity, including scheduled or manual execution, has no automatic job retries or missed-run recovery. MQTT reports are operational information. Test a restore independently to verify data and application consistency.
- Extra destinations reduce the chance of losing a single copy. Copies reachable with the same credentials or mounted write access remain vulnerable to compromise or ransomware. Immutable and offline storage require independent controls.

## Running directly on Linux

Install Bash 5+, GNU coreutils, GNU findutils, GNU tar/gzip, util-linux, procps, rsync, OpenSSH client, jq, tzdata, Mike Farah yq v4, and Supercronic. Add mosquitto-clients when using MQTT or Docker CLI when a hook needs it. See the [Dockerfile](Dockerfile) for pinned yq and Supercronic releases and their SHA-256 digests. Native runs use the effective operator's privileges and filesystem paths.

```bash
state_root="${XDG_STATE_HOME:-$HOME/.local/state}/backupeverything"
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

Both test images contain Bats and loopback MQTT and SSH services. The modern test image also contains ShellCheck. The Docker suite runs from a Linux host with Bats, jq, Docker, and Compose. It uses generated host paths and temporary named state volumes to exercise fresh Compose startup, missing binds, recreation, and a real minute-scheduled run.

Run the same tests on the Docker Engine 19.03 host to verify its kernel, seccomp profile, Compose version, and Docker API negotiation with the socket hook. These tests use isolated fixtures.

```bash
export BACKUP_BASE_IMAGE=rockylinux/rockylinux:8 DOCKER_BUILDKIT=0
docker build --target runtime --build-arg BACKUP_BASE_IMAGE -t backupeverything:legacy .
docker build --target test --build-arg BACKUP_BASE_IMAGE -t backupeverything:legacy-test .
docker run --rm backupeverything:legacy-test
BACKUP_TEST_IMAGE=backupeverything:legacy bats --print-output-on-failure tests/docker
```

The implementation uses Bash to orchestrate tools, yq to parse YAML, jq to validate and produce JSON, and a private state volume with atomically replaced JSON files. See [DESIGN.md](DESIGN.md) for safety decisions and [CHANGELOG.md](CHANGELOG.md) for release history.
