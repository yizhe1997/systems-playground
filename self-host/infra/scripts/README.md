# Infra scripts

*Deploy Infra - Scripts* copies these to `$INFRA_BASE_DIR` on the host, with an `.env` written from the repository's variables and secrets.

| Script | Run by | What it does |
|---|---|---|
| `wsl-startup.sh` | `systems-playground-infra.service`, at boot | Starts every stack in this layer, the registry first |
| `wsl-shutdown.sh` | The same unit, at shutdown | Stops them |
| `wsl-backup.sh` | `systems-playground-infra-backup.timer`, daily | Backs up this layer ([backups](../../../docs/operations/backups.md)) |
| `pg-restore.sh` | You, by hand | Restores one Postgres dump ([restore](../../../docs/operations/backups.md#restore)) |
| `cloudflared-sync.sh` | `cloudflared-sync.service` | Keeps the tunnel's routes in line with the container labels (below) |

The unit files are in [`systemd/`](systemd/), and [boot](../../../docs/setup/boot.md) explains each one.

## Settings

| Name | Type | Required? | Notes |
|---|---|---|---|
| `INFRA_BASE_DIR` | variable | Yes | No default |
| `TUNNEL_NAME` | variable | No | Default `tunnel` |
| `CLOUDFLARED_SYNC_ENABLED` | variable | No | Default `false`. After setting it to `true`, deploy the scripts, then re-run `bootstrap.sh` to install the service. |
| `BACKUP_DIR`, `BACKUP_RETENTION_DAYS`, `DISCORD_WEBHOOK_INFRA_ALERTS` | | No | See [backups](../../../docs/operations/backups.md#settings) |

The scripts log to `$INFRA_BASE_DIR/logs`. The tunnel units log to the journal instead.

## Automatic Cloudflare Tunnel routing

How to label a service is in [networking](../../../docs/architecture/networking.md#routes-come-from-labels). This is what the script does with the labels.

Every 30 seconds (`CLOUDFLARED_SYNC_INTERVAL`) it scans the running containers. When the set of labelled ones changed, it rewrites the marked block in `~/.cloudflared/config.yml`, creates any missing DNS record, and restarts `cloudflared`.

- A container missing either the hostname or the port label is skipped. It never guesses a port.
- `cloudflare.tunnel.block-paths` becomes a 404 rule placed before the service's own rule. The path still works on the host. Join several paths with `|`. A value that doesn't start with `^/`, or holds unexpected characters, leaves the hostname unrouted and logs a warning.

## Why the registry starts first

The startup script goes through the stacks in alphabetical order, which would put n8n before the registry its image comes from. So it starts the registry first and waits until it answers. An unauthenticated request gets a `401` even when the registry is ready, so the check accepts any HTTP answer.

## How volumes get scoped to this layer

Each stack's folder name is its Compose project name, and Compose labels every volume with it. The backup script uses that label to pick this layer's volumes and leave the apps' alone. n8n's two volumes are `external`, so they carry no label and are listed in the script by name.
