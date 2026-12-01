# Design

## Implementation plan

1. Define and validate the configuration and centralized filesystem mapping.
2. Implement logged synchronization, hooks, archives, copies, and narrow retention.
3. Add locking, persistent status, MQTT, scheduling, and the CLI entrypoints.
4. Verify with isolated Bats and Docker tests, then document installation and restores.

## Runtime decisions

- The YAML decoder produces JSON once per configuration load. The jq schema validates input before merging defaults. Nested maps merge recursively, and lists replace existing lists. The scheduler freezes the validated config for the container lifetime. Validation commands can check edited YAML independently.
- Compose mounts the selected host tree at `/host`. YAML paths are absolute within that tree, so changing `BACKUP_HOST_ROOT` changes the host paths without rewriting the YAML. Native runs use the host root with an empty `HOST_ROOT`.
- Configured local destination roots must exist unless their own settings enable `force`. Child directories are created within an existing mirror. Default run logs use private state storage, and an explicitly configured log directory must exist.
- Write roots are dedicated and disjoint. Linux mount information verifies coverage and read-only flags. The engine checks filesystem identities for aliasing, rejects symlink components on configured roots, and refuses nested transfer mounts. External identities under a mapped root require a marker on the expected mount.
- Each source uses its own rsync operation so `--delete-delay` is contained within that source's mirror subtree. Source directory links are copied as links. Rsync can update multiple files before a later operation fails. Optional archives are verified before atomic rename and serve as completed historical artifacts.
- A job lock is acquired before the shared or exclusive execution lock. A subprocess supervisor keeps the job's locks while a managed command is active, including if the caller is abruptly killed. A separate reporting lock orders state writes and MQTT publication. The supported deployment has one scheduler and its CLI clients per state and destination set.
- The engine captures failures explicitly. Exit 1 represents a required operation failure, exit 3 represents a completed primary backup with secondary or continued errors, and exit 4 represents a skipped invocation. Only status `success` advances the successful timestamp. Startup reconciles stale `running` reports after checking the corresponding lock.
- Remote copies use a restricted SSH destination, strict host key validation, staging, digest verification, and a common retention routine invoked on the remote. Remote checkout and services have no dependency on the Docker socket.
- A dry run performs read-only configuration and filesystem checks. It defers remote access and skips a native rsync preview if the receiving parent does not exist. Operations that would rely on pre-commands are shown as estimates.

## Scope decisions

- Mapped `required_mount` uses a same-mount sentinel because a Docker bind cannot establish that the expected external filesystem was mounted on the host. Native mode accepts the kernel's exact mountpoint check alone.
- Mirror and archive directories must be disjoint. The default archive directory is a sibling of the mirror root. Use an explicitly mounted archive path if the parent of the mirror is outside a writable bind.
- Completed archives and logs include epoch nanoseconds and random entropy in addition to the human-readable timestamp. This avoids common filename collisions and supplies a chronological retention key across timezone changes.
- Retained MQTT job topics report the latest real run. Duplicate skips are non-retained events. A startup configuration failure is emitted on stderr because a trusted MQTT destination may be unavailable.
- Shell hooks and remote server commands are administered dependencies. Exact application consistency and the effect of administrative mount changes during transfer remain outside the engine's control.
