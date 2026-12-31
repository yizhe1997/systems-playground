# Troubleshooting

Problems that have actually happened, what they look like, and the fix. Start from the logs: Grafana (`http://localhost:3030` on the host) has every container's logs in Loki and host and container metrics in Prometheus. On the host, use `docker ps` and `docker logs <container>`.

## The host is down after a reboot

If the host is up but services aren't, see [boot](../setup/boot.md#check).

**On WSL2,** the VM itself may not have started. Don't open Ubuntu to look around. Starting `wsl.exe` boots the VM and hides the fault. Check from Windows first:

```powershell
Get-ScheduledTask "WSL Startup" | Select-Object State
(Get-ScheduledTask "WSL Startup").Actions.Arguments     # must contain "sleep infinity"
Get-ScheduledTaskInfo "WSL Startup" | Select-Object LastRunTime, LastTaskResult
```

`State` should be `Running`. Afterwards, inside Ubuntu, `journalctl --list-boots` will show it: a boot that lasted only seconds means the VM started but nothing kept it alive ([host setup](../setup/host-setup.md#start-the-vm-at-boot)). `wsl -l -v` can say `Running` only because Docker Desktop started its own distro, so don't trust it alone.

## `*.ts.net` stalls, but only from the WSL2 host PC

WSL's `eth0` MTU has dropped to 1280. `ip link show eth0` confirms it. `wsl-startup.sh` fixes this at boot. Until the next boot: `sudo ip link set dev eth0 mtu 1500` ([why](../setup/host-setup.md#if-tailscale-is-installed-on-windows)).

## The AI server's GPU numbers are missing

`journalctl -u nvidia_gpu_exporter -n 5` on the AI server says `ERROR_LIB_RM_VERSION_MISMATCH`: Ubuntu updated the NVIDIA driver while the old one was still loaded. The models that are already running keep working. Reboot the server.

## A public hostname doesn't answer

1. The container must be running and have both `cloudflare.tunnel.hostname` and `cloudflare.tunnel.port` labels: `docker inspect <container> --format '{{json .Config.Labels}}'`.
2. `journalctl --user -u cloudflared-sync.service` shows each hostname it routed, or why it skipped one.
3. `~/.cloudflared/config.yml` should have the route inside the managed block, and `cloudflared tunnel info <tunnel>` should show active connections.

## A deploy is stuck or failed

| Symptom | Cause | Fix |
|---|---|---|
| The job sits in *Queued* | The runner is offline (the host is off, or the runner service stopped) | Start the host, or `sudo ./svc.sh start` in `~/actions-runner`. Jobs queued for more than 24 hours are cancelled: re-run them. |
| `TLS handshake timeout` pulling from Docker Hub | Docker Hub was flaky | Re-run the job |
| `bao-run` fails with a connection error | OpenBao is down | `docker ps` in `~/infra/openbao`. OpenBao has to be up for any deploy. |
| `bao-run` fails with HTTP 400 or 403 on login | The workflow lacks `permissions: id-token: write`, or it ran from a branch other than `main` | Add the permission; deploys only work from `main` |
| `bao-run: no BAO_TOKEN and no GitHub OIDC token` | Same as above: no `id-token: write` | Add the permission |
| `... must be set in OpenBao (secret/infra)` | The secret is missing from OpenBao | Add it in the OpenBao UI (`secret/infra`, new version) and re-run |
| `... repository variable must be set` | A GitHub variable is missing | Settings → Secrets and variables → Actions → Variables |

To run a stack by hand on the host with its secrets, use `python3 ~/infra/openbao/bao-run.py -- docker compose up -d` from the stack's folder, [with `BAO_TOKEN` set](../../self-host/infra/openbao/README.md#running-a-command-with-the-secrets). Don't run `docker compose config` there: it prints the resolved secrets.

## Renovate isn't opening PRs

Open **Actions → Renovate** and read the latest run.

| Log says | Fix |
|---|---|
| `Bad credentials` / 401 | `RENOVATE_TOKEN` has expired. Generate a new fine-grained token and replace the secret ([image updates](image-updates.md)). |
| `Workflows update rejection - aborting branch` | The token is missing the **Workflows** permission. Add it. |
| Nothing failed, but no PR | The release is younger than 3 days. It is listed under *Pending Status Checks* on the Dependency Dashboard. |

## dsh

- **Not up after a reboot.** It isn't started by the boot script on purpose. Its containers come back through `restart: unless-stopped`. If they're gone, run *Deploy Infra - dsh*.
- **Restart loop, `No usable native binding found`.** A dsh release whose native addon copies itself into `/tmp`, which the compose file mounts noexec. The Dockerfile sets `NARB_DISABLE_NATIVE_CACHE=1` to load it in place. Keep that line when bumping dsh.
- **Build fails with `ETARGET` after a version bump.** The `@deepseek-ai/*` sub-packages were published after `DSH_DEPS_BEFORE`. Move that date just past the last one ([dsh README](../../self-host/infra/dsh/README.md)).
- **Need a launch link.** Run *dsh - Send Launch Link*, or `sh link.sh` in `~/infra/dsh`.

## Restoring data

See [backups](backups.md#restore).
