# Boot and supervision

systemd owns startup and shutdown, the same way on every kind of host. `bootstrap.sh` installs and enables all of the units below ([host setup](host-setup.md#1-bootstrap)). On WSL2, the only extra piece is the Windows task that starts the VM.

<a href="../diagrams/boot-supervision-chain.html">
  <img src="../diagrams/boot-supervision-chain.png" alt="Boot and supervision chain: Windows Task Scheduler wakes WSL2, systemd takes over, the infra and apps oneshots run in order, cloudflared and cloudflared-sync start under lingering systemd --user." width="720" />
</a>

## Units

| Unit | Type | Runs as | What it does |
|---|---|---|---|
| `docker.service` | Docker's own | root | Enabled at boot. Containers with `restart: unless-stopped` come back as soon as the daemon starts. |
| `systems-playground-infra.service` | oneshot, `RemainAfterExit=yes` | root | `wsl-startup.sh` / `wsl-shutdown.sh` in `$INFRA_BASE_DIR`: starts every `*/docker-compose.yml` there. Infisical goes first, then the registry, then everything else. |
| `systems-playground-apps.service` | oneshot, `RemainAfterExit=yes` | root | The same for `$APP_BASE_DIR`. `After=` the infra unit, but not `Requires=` it, so an infra failure doesn't block the apps. |
| `cloudflared.service` | simple, `Restart=always` | your user | The tunnel client. |
| `cloudflared-sync.service` | simple, `Restart=always` | your user | The label-driven route sync. Installed only when `CLOUDFLARED_SYNC_ENABLED=true`. |
| `systems-playground-{infra,apps}-backup.timer` | daily, `Persistent=true` | root | The nightly `wsl-backup.sh` for each layer. A run missed while the host was off happens once it is back ([backups](../operations/backups.md)). |

The unit files live in [`self-host/infra/scripts/systemd/`](../../self-host/infra/scripts/systemd/) and [`self-host/apps/scripts/systemd/`](../../self-host/apps/scripts/systemd/). Bootstrap fills in the paths when it installs them.

The two cloudflared units are user units (`~/.config/systemd/user/`). `loginctl enable-linger` makes them start at boot without anyone logging in. To restart `cloudflared`, `cloudflared-sync.sh` signals its cgroup directly instead of calling `systemctl --user restart`, because that call needs a D-Bus session bus, which WSL doesn't reliably create for a lingering user.

The `wsl-` prefix on the scripts is left over from when the repo targeted only WSL. The scripts are plain bash. How they order and discover services: [infra scripts README](../../self-host/infra/scripts/README.md), [apps scripts README](../../self-host/apps/scripts/README.md).

## Not started at boot

- **dsh and Tradecraft.** Their deploys write the compose file as `compose.yml`, so the `*/docker-compose.yml` glob skips them. A bare `docker compose up -d` without Infisical would recreate them with blank secrets. Their containers still come back through `restart: unless-stopped` ([dsh README](../../self-host/infra/dsh/README.md), [Tradecraft README](../../self-host/apps/tradecraft/README.md)).
- **Secrets at boot.** The boot scripts run `docker compose up -d` with no Infisical. A stack that gets its secrets only from Infisical (Hindsight, for example) has `:?` guards in its compose file. For that stack the boot run fails without changing anything, and the existing containers come back through `restart: unless-stopped`.

## Check

```bash
systemctl status systems-playground-infra.service systems-playground-apps.service
systemctl --user status cloudflared.service cloudflared-sync.service
docker ps
cloudflared tunnel info <tunnel-name>
```

When something is missing, look at `journalctl -u systems-playground-infra.service -u systems-playground-apps.service`, `journalctl --user -u cloudflared.service -u cloudflared-sync.service`, and `~/infra/logs/wsl-startup.log` / `~/apps/logs/wsl-startup.log`. For a host that is down after a power cut, see [troubleshooting](../operations/troubleshooting.md#the-host-is-down-after-a-reboot).
