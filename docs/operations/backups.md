# Backups and restores

Each layer (infra and apps) backs itself up every night with its own `wsl-backup.sh`, started by its own systemd timer ([boot](../setup/boot.md)). The two never share a folder. Backups stay on the host: there is no off-host copy, so a dead disk loses them too. Up to a day of data can be lost.

## What a run saves

Each run makes one folder, `backups/<YYYYMMDD_HHMMSS>/`. Don't mix files from different runs when you restore.

| File | What it is |
|---|---|
| `pg_<folder>_<service>.dump` | A `pg_dump -Fc` of one Postgres database, taken while the service runs. If a dump fails, that database's volume is tarred instead and an alert is sent. |
| `volume_<name>.tar.gz` | Every other Docker volume of that layer. `<name>` is the exact volume name. |

dsh is not backed up: the script finds stacks by their `docker-compose.yml`, and dsh is deployed as `compose.yml`.

## Settings

| What | Where to set it | Default |
|---|---|---|
| Frequency | `OnCalendar=` in `self-host/<layer>/scripts/systemd/systems-playground-<layer>-backup.timer`, then re-run `bootstrap.sh` | `daily` |
| Retention | repo variable `BACKUP_RETENTION_DAYS` (infra) / `APP_BACKUP_RETENTION_DAYS` (apps) | 14 days |
| Folder | repo variable `BACKUP_DIR` (infra) / `APP_BACKUP_DIR` (apps) | `backups/` in the layer's folder |
| Failure alerts | GitHub secret `DISCORD_WEBHOOK_INFRA_ALERTS` | off if unset |
| Which databases are dumped | `PG_DATABASES=(...)` in the layer's `wsl-backup.sh`, as `<folder>:<compose service>`. Add an entry when a new service brings its own Postgres. | see the script |

## Run one now

- **On the host:** `sudo systemctl start systems-playground-infra-backup.service` (or `-apps-`). The log is `logs/wsl-backup.log` in the layer's folder, and `systemctl list-timers 'systems-playground-*-backup.timer'` shows the schedule.
- **From GitHub:** Actions → **Backup Now** → Run workflow. Tick *Postgres dumps only* for a quick safety copy before a risky change. You can also name specific databases (`n8n:db`).

## Restore

Restores are always done by hand, never by a workflow, because they overwrite live data. In the commands below, `BASE` is the layer's folder (`$INFRA_BASE_DIR` or `$APP_BASE_DIR`) and `RUN` is the backup run's folder.

### On a fresh host

1. Deploy the stacks first, so their folders exist. *Deploy Infra - OpenBao* also writes the unseal key into its `.env`.
2. Restore `volume_openbao_data.tar.gz`, start OpenBao, and check that `docker exec openbao bao status` shows `Sealed false`. Every other deploy needs OpenBao, and its data is useless without the same `OPENBAO_UNSEAL_KEY`.
3. Restore everything else in any order.

### A Postgres database

```bash
# 1. Stop the app, not its database
cd "$BASE/<folder>" && docker compose stop <app service>

# 2. Make sure the database is up, then restore into it
docker compose up -d <postgres service>
"$BASE/pg-restore.sh" <folder>:<postgres service> "$RUN/pg_<folder>_<postgres service>.dump"

# 3. Start the app again
docker compose start <app service>
```

The restore is one transaction, so a failed one leaves the current data alone.

### A Docker volume

```bash
VOLUME="<name>"   # from the volume_<name>.tar.gz filename

# 1. Stop whatever uses the volume
cd "$BASE/<folder>" && docker compose stop

# 2. Make sure the volume exists (harmless if it already does)
docker volume create "$VOLUME"

# 3. Replace its contents with the backup
docker run --rm -v "$VOLUME":/volume -v "$RUN":/backup \
  alpine sh -c "rm -rf /volume/* && tar xzf /backup/volume_${VOLUME}.tar.gz -C /volume"

# 4. Start again (`up -d` if it was never running)
docker compose start
```
