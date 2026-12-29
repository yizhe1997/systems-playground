# Apps scripts

The apps layer's copy of the [infra scripts](../../infra/scripts/README.md). *Deploy App - Scripts* copies them to `$APP_BASE_DIR` on the host, with an `.env` written from the repository's variables and secrets.

| Script | Run by | What it does |
|---|---|---|
| `wsl-startup.sh` | `systems-playground-apps.service`, at boot, after infra | Pulls and starts every app that has a `docker-compose.yml` |
| `wsl-shutdown.sh` | The same unit, at shutdown | Stops them |
| `wsl-backup.sh` | `systems-playground-apps-backup.timer`, daily | Backs up this layer ([backups](../../../docs/operations/backups.md)) |
| `pg-restore.sh` | You, by hand | Restores one Postgres dump ([restore](../../../docs/operations/backups.md#restore)) |

The unit files are in [`systemd/`](systemd/), and [boot](../../../docs/setup/boot.md) explains each one.

## Settings

| Name | Type | Required? | Notes |
|---|---|---|---|
| `APP_BASE_DIR` | variable | Yes | No default |
| `APP_BACKUP_DIR`, `APP_BACKUP_RETENTION_DAYS`, `DISCORD_WEBHOOK_INFRA_ALERTS` | | No | See [backups](../../../docs/operations/backups.md#settings) |

The scripts log to `$APP_BASE_DIR/logs`.

Volumes are scoped to this layer [the same way as infra's](../../infra/scripts/README.md#how-volumes-get-scoped-to-this-layer). Apps that keep data in SQLite are stopped for a moment while their volume is copied (`STOP_BEFORE_SNAPSHOT` in `wsl-backup.sh`).
