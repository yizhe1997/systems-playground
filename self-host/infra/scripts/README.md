# Scripts

Deployed to `$INFRA_BASE_DIR` on the host by `deploy-infra-scripts.yml`, along with an `.env` written from repo Variables/Secrets.

| Name | Type | Required? | Notes |
|---|---|---|---|
| `INFRA_BASE_DIR` | var | Yes | Real path, no safe default possible. |
| `TUNNEL_NAME` | var | No | Falls back to `tunnel` — confirmed to match the actual tunnel name, safe to leave unset. |
| `DISCORD_WEBHOOK_INFRA_ALERTS` | secret | No | Leave empty to disable alerts entirely. |
| `BACKUP_DIR` | var | No | Falls back to `$SCRIPT_DIR/backups` (i.e. `$INFRA_BASE_DIR/backups`). Deliberately nested inside this layer's own directory, not a sibling of it — see the apps layer's `APP_BACKUP_DIR`, which uses a different GH var name specifically so the two layers' backups can never collide into the same folder. |
| `BACKUP_RETENTION_DAYS` | var | No | Falls back to `14`. |
| `CLOUDFLARED_SYNC_ENABLED` | var | No | Falls back to `false` (off) — deliberately opt-in, since it changes running behavior (auto-restarts cloudflared on config changes). Set to `true`, then re-run `scripts/bootstrap.sh` to actually install and start `cloudflared-sync.service` — setting the variable alone only updates `.env` on the next CI deploy, it doesn't start anything by itself. See below and `docs/DEPLOYMENT.md` section 2. |

No `CLOUDFLARED_LOG_DIR` anymore — `cloudflared`/`cloudflared-sync` run under `systemd` now (see below), whose own journal (`journalctl --user -u cloudflared.service`) replaced the explicit log-file redirect. There's also no `INFRA_LOG_DIR` GitHub var wired here at all (same as `APP_LOG_DIR` on the apps side) — `wsl-startup.sh`/`wsl-backup.sh`'s own fallback (`$SCRIPT_DIR/logs`, which always equals `$INFRA_BASE_DIR/logs` once deployed) is the only value anyone would realistically want. This is purely where these scripts write their own log output (`wsl-startup.log`, `wsl-backup.log`) — not container or app logs.

| Script | Runs when | What it does |
|---|---|---|
| `wsl-startup.sh` | `ExecStart` of the `systems-playground-infra.service` systemd oneshot (installed by `scripts/bootstrap.sh`) | Brings up every `self-host/infra/*/docker-compose.yml` (Infisical first, health-checked, since everything else depends on it for secrets; the self-hosted registry second, reachability-checked, since services like n8n pull their image from it rather than a public registry — see below). No longer starts Docker itself or the Cloudflare tunnel/sync loop — those are `systemd`'s job now (`docker.service`, `cloudflared.service`, `cloudflared-sync.service`), independent of this script's own lifecycle. See `docs/DEPLOYMENT.md` section 2 for the full picture, including the one Windows-side step this doesn't cover on a WSL2 host. |
| `wsl-shutdown.sh` | `ExecStop` of the same `systems-playground-infra.service` unit | Stops every discovered infra service. |
| `wsl-backup.sh` | Daily, via `systems-playground-infra-backup.timer` (systemd, installed by `scripts/bootstrap.sh`). See below. | Dumps each Postgres database (`pg_dump -Fc`, no downtime), backs up every other Docker named volume belonging to an infra-layer service, plus known bind-mounted paths (Filebrowser's files, Infisical's `.env`). Scoped to this layer only — see "How volumes get scoped" below. The apps layer has its own independent `wsl-backup.sh` (`self-host/apps/scripts/`) for its own volumes. |
| `cloudflared-sync.sh` | Opt-in (`CLOUDFLARED_SYNC_ENABLED=true`), runs as its own `cloudflared-sync.service` systemd user unit, `Restart=always` | Keeps `~/.cloudflared/config.yml`'s ingress rules — and the matching Cloudflare DNS records — in sync with whichever running containers (anywhere on the host, not just this layer) are labelled `cloudflare.tunnel.hostname` / `cloudflare.tunnel.port`. See "Automatic Cloudflare Tunnel routing" below. |

`systemd/` in this directory holds the unit files `scripts/bootstrap.sh` installs for this layer (`cloudflared.service`, `cloudflared-sync.service` as user units in `~/.config/systemd/user/`; `systems-playground-infra.service` and `systems-playground-infra-backup.service`/`.timer` as system units in `/etc/systemd/system/`, plus enabling Docker's own `docker.service`) — see `docs/DEPLOYMENT.md` section 2 for what each one does and why `cloudflared`/`cloudflared-sync` specifically are user-level rather than system-level.

## Automatic Cloudflare Tunnel routing

Adding a new public-facing service used to mean two manual steps: hand-editing `~/.cloudflared/config.yml` to add an `ingress` entry, then separately visiting Cloudflare's dashboard to add the matching DNS record. `cloudflared-sync.sh` replaces both with two Docker labels on the service itself:

```yaml
labels:
  - cloudflare.tunnel.hostname=myservice.yourdomain.com
  - cloudflare.tunnel.port=8082   # the HOST port the service is published on
```

Every ~30s (`CLOUDFLARED_SYNC_INTERVAL`, default 30), the script re-scans every running container on the host for both labels, regenerates the block between two marker comments in `config.yml` (`bootstrap.sh` templates those markers into a fresh `config.yml` automatically — see step 8 there), runs `cloudflared tunnel route dns` for any hostname that needs one, and restarts `cloudflared` to pick up the change via `systemctl --user restart cloudflared.service` — not a manual `pkill`/`nohup` — since `cloudflared` runs as its own supervised systemd unit now (see above) and a bare restart alongside `Restart=always` would race it. Missing either label skips that container entirely — it never guesses a port. Anything outside the marker block (the tunnel/credentials-file header, the catch-all 404, or any entry you'd rather manage by hand) is left untouched.

To keep some paths of a published service off the internet, add `cloudflare.tunnel.block-paths=<regex>` (for example `^/+metrics`). The sync puts a `service: http_status:404` rule for that hostname and path before the service's own rule, so cloudflared answers 404 without forwarding, while the path still works on the host (`http://localhost:<port>/...`). Join several paths with `|` in one regex. A value that does not start with `^/` or holds other characters leaves the hostname unrouted, with a warning, as a bad Access pair does.

Off by default (`CLOUDFLARED_SYNC_ENABLED` falls back to `false`) — turning it on is a deliberate choice, since it means `cloudflared` can restart itself automatically whenever a labelled container's set changes.

## Why the registry starts second

`wsl-startup.sh` discovers services by globbing `$SCRIPT_DIR/*/docker-compose.yml` and, absent any special-casing, would start them in whatever order that glob returns — alphabetical on most filesystems, which puts `n8n` before `registry`. That's backwards: n8n's compose file pulls a prebuilt image from the self-hosted registry (`${REGISTRY_HOST}/systems-playground-n8n`) rather than building locally, so if `docker compose pull` runs for n8n before the registry container is up and accepting connections, the pull fails and n8n never starts. The script special-cases the registry the same way it special-cases Infisical: start it, then poll until it's reachable, before moving on to the general "everything else" loop. The reachability check deliberately uses `curl -s -o /dev/null` (checking curl's own exit code) rather than `curl -f` (checking HTTP status) — the registry requires htpasswd auth on `/v2/`, so a fully-up registry still returns `401`, which `-f` would misread as "not ready."

## How volumes get scoped to this layer

`wsl-backup.sh` discovers services the same way `wsl-startup.sh` does: any subdirectory of `$INFRA_BASE_DIR` with its own `docker-compose.yml` (see [`self-host/infra/README.md`](../README.md) for the current list — not repeated here, since it changes independently of this doc). Each discovered directory's basename doubles as its Docker Compose project name (nothing here ever overrides it with `-p`). Docker Compose auto-tags every volume it creates with `com.docker.compose.project=<project-name>`, so `wsl-backup.sh` filters `docker volume ls` by that label per discovered directory rather than backing up every volume on the host — that's what keeps this layer's backups from also scooping up the apps layer's volumes (portfolio's redis/rabbitmq/redpanda, etc.).

One exception: n8n's two volumes are declared `external: true` with fixed names, so they never carry the project label (Compose references external volumes, it doesn't create/tag them) — they're listed explicitly in the script instead.

## Scheduling the backup

`wsl-backup.sh` runs daily via `systems-playground-infra-backup.timer` (`self-host/infra/scripts/systemd/`), installed and enabled by `scripts/bootstrap.sh` alongside the other systemd units — see `docs/DEPLOYMENT.md` section 2. `Persistent=true` on the timer means a missed run (host was off at the scheduled time) fires once the host is back, rather than silently skipping that day. Trigger one manually any time with `sudo systemctl start systems-playground-infra-backup.service`; check `systemctl list-timers systems-playground-infra-backup.timer` for when it last/next runs.

Each run writes into a fresh timestamped folder under `$BACKUP_DIR` (default `$INFRA_BASE_DIR/backups`) and prunes anything older than `$BACKUP_RETENTION_DAYS` days (default 14).

## What's in a backup

Everything from one run lives together under `$BACKUP_DIR/<YYYYMMDD_HHMMSS>/` — treat that whole folder as one point-in-time snapshot, don't mix files from different runs when restoring.

| File pattern | What it is | Restore target |
|---|---|---|
| `pg_<directory>_<service>.dump` | A `pg_dump -Fc` of one Postgres database, taken with the service still running. That service's data volume is then **not** tarred (the dump replaces it); if a dump fails, the volume is tarred live as a fallback and an alert fires. | `pg-restore.sh <directory>:<service> <file>` — see "Restoring a Postgres database". |
| `volume_<name>.tar.gz` | A Docker named volume, contents tarred from its root. `<name>` is the exact Docker volume name at backup time (check `docker volume ls` or just read the filename). | Recreate/locate the Docker volume `<name>`, extract into it. |
| `bind_filebrowser_files.tar.gz` | Filebrowser's `data/files` directory (the actual resume/CMS files — not covered by any Docker volume). | `$INFRA_BASE_DIR/filebrowser/data/` |
| `bind_infisical_env.tar.gz` | Infisical's own `.env` — its bootstrap `INFISICAL_ENCRYPTION_KEY`/`INFISICAL_AUTH_SECRET`, not stored anywhere else. | `$INFRA_BASE_DIR/infisical/` |

## Restoring

**Read this part first, don't skip straight to the commands:** if you're restoring Infisical from scratch (new host, or its volume got wiped), the `.env` file must go back *before* you touch its Postgres volume or start the container. Everything in Infisical's database is encrypted with the key in that `.env` — restore the database without it and every secret in there is permanently unreadable, backup or not. There's no recovery path if you get this order wrong.

Recommended order for a full disaster-recovery restore (fresh host):

1. Deploy this repo's compose files to the host as usual (via the deploy workflows, or manually) — you need the directory structure in place before restoring into it.
2. Restore `bind_infisical_env.tar.gz` into `$INFRA_BASE_DIR/infisical/` first.
3. Bring up only Infisical's `db` container and restore `pg_infisical_db.dump` with `pg-restore.sh` (see "Restoring a Postgres database"), then restore `volume_<infisical redis_data>.tar.gz` (generic recipe below).
4. Start Infisical, confirm it's healthy (`curl http://localhost:8090/api/status` — port comes from [its docker-compose.yml](../infisical/docker-compose.yml), check there if this ever changes) before doing anything else.
5. Restore every other infra service's volumes and bind-mounted paths in any order — n8n, Filebrowser (needs both its volumes *and* `bind_filebrowser_files.tar.gz` to get files back, not just one), uptime-kuma, registry. Watchtower needs nothing restored — it only mounts the Docker socket, no persistent state. Portfolio and other apps are backed up separately — see [the apps-layer scripts README](../../apps/scripts/README.md).

### Restoring a Docker volume

```bash
BACKUP_RUN="/path/to/backups/<timestamp>"   # the folder for the run you're restoring
VOLUME="<name>"                              # from the volume_<name>.tar.gz filename

# 1. Stop whatever container(s) use this volume
cd "$INFRA_BASE_DIR/<service>" && docker compose stop

# 2. Make sure the volume exists (harmless if it already does)
docker volume create "$VOLUME"

# 3. Extract the backup into it, wiping anything already there first
docker run --rm \
  -v "$VOLUME":/volume \
  -v "$BACKUP_RUN":/backup \
  alpine sh -c "rm -rf /volume/* && tar xzf /backup/volume_${VOLUME}.tar.gz -C /volume"

# 4. Restart
cd "$INFRA_BASE_DIR/<service>" && docker compose start   # or `up -d` if it was never running
```

### Restoring a Postgres database

```bash
# 1. Stop the app that uses the database (not the Postgres container itself)
cd "$BASE/<directory>" && docker compose stop <app service>

# 2. Make sure the Postgres container is up, then restore (one transaction: a failure leaves the old data in place)
cd "$BASE/<directory>" && docker compose up -d <postgres service>
"$BASE/pg-restore.sh" <directory>:<postgres service> "$BACKUP_RUN/pg_<directory>_<service>.dump"

# 3. Start the app again
cd "$BASE/<directory>" && docker compose start <app service>
```

`$BASE` is `$INFRA_BASE_DIR`. The list of databases is `PG_DATABASES` at the top of `wsl-backup.sh`; add a line there when a new service brings its own Postgres. Restoring needs a running container of the same service, so on a fresh host bring up the (empty) Postgres container first, then restore into it.

**Later options (not built):** a UI such as Backrest (restic) could back up the `backups/` folder with deduplication and encryption, and send it off-host when a target exists. It need not be Postgres-only: any other datastore added later can use the same folder. Off-host copies are skipped for now to save money.

### Restoring a bind-mounted path

```bash
tar xzf bind_filebrowser_files.tar.gz -C "$INFRA_BASE_DIR/filebrowser/data/"
tar xzf bind_infisical_env.tar.gz -C "$INFRA_BASE_DIR/infisical/"
```

## Note on ADR 003

[ADR 003](../../apps/portfolio/adrs/003-secure-resume-storage.md) previously stated Filebrowser's files were already "backing up via our existing `wsl-backup.sh` cron job" — that was inaccurate (no schedule ever existed) and has been corrected in the ADR (2026-07-16) to say the script is deployed but not yet scheduled, matching this doc.
