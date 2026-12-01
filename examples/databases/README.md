# Database exports

Run the commands from this directory. The supplied `docker-compose.yaml` and `config.yaml` form the example deployment.

The four jobs export MariaDB at 02:00, MySQL at 02:15, PostgreSQL at 02:30, and SQLite at 02:45. Each writes one `backup.sql` mirror and keeps seven completed archives. The example uses the Docker socket for `docker exec`. Prepare the read-only export bind before startup so the application containers have a place to write their dumps.

```bash
base=/srv/docker-backup-demo/databases
sudo install -d "$base/exports/"{mariadb,mysql,postgres,sqlite}
```

Configure the existing application containers with these bind mounts before deployment. Update the container names in the hooks if yours differ. Set jobs for databases you do not run to `enabled: false`.

| Container | Host source mounted at `/exports` (read-write) | Extra requirements |
| --- | --- | --- |
| `mariadb` | `/srv/docker-backup-demo/databases/exports/mariadb` | `mariadb-dump` and a private read-only `/run/secrets/backup.cnf` client file |
| `mysql` | `/srv/docker-backup-demo/databases/exports/mysql` | `mysqldump` and the same client-file arrangement |
| `postgres` | `/srv/docker-backup-demo/databases/exports/postgres` | `pg_dump` and local auth or a mode-0600 `.pgpass`. Set `POSTGRES_USER` or `POSTGRES_DB` for a custom role or database. |
| `application` | `/srv/docker-backup-demo/databases/exports/sqlite` | The SQLite CLI and the existing database at `/db/application.db` |

Grant each export directory to the account that writes inside that container. For PostgreSQL use the numeric identity from `docker exec postgres id postgres`. MariaDB and MySQL option files use a `[client]` section with `user` and `password` obtained from the deployment's secret store. Use accounts with the required dump privileges.

```bash
sudo install -d "/srv/docker-backup-demo/databases/"{backups,archives,logs}
docker compose up -d --build
docker compose exec backup backup --job mariadb
docker compose exec backup backup --all
sudo find "$base/archives" -type f -name '*.tar.gz'
```

Each hook writes a private temporary file and renames it only after the dump succeeds. If the command fails, the previous dump remains and that job stops. The SQL files may include credentials or user data from the database, so restrict access to the exported data, logs, and archives. See [database consistency and restoration](../../README.md#database-exports-and-consistency).

See the [main manual](../../README.md) for CLI exit codes, troubleshooting, and restore steps.
