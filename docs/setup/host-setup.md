# Host setup

How to build the host from nothing: a fresh Ubuntu 22.04+ machine to everything in the [system overview](../architecture/overview.md) running. It can be bare metal, a VM, a cloud instance or WSL2. On WSL2, also do [Running on WSL2](#running-on-wsl2).

Do the sections in order. Each one ends with a check.

## What you need

- **An Ubuntu 22.04+ machine.**
- **This repo on GitHub, with admin access.** The runner and the repository variables are set up from it.
- **A domain on a Cloudflare account** (the free plan is enough). Public services are `<subdomain>.<domain>`.
- **Optional: a Tailscale account**, to reach the owner-only services from your other devices ([setup](../architecture/networking.md#tailscale-one-time-setup)). Without it they are [reachable on the host](../architecture/networking.md#without-tailscale).

## 1. Bootstrap

[`scripts/bootstrap.sh`](../../scripts/bootstrap.sh) does every mechanical step and is safe to re-run. Each step checks the current state first. It:

- installs `git`, `cloudflared` and, when `docker` doesn't already work, Docker Engine from Docker's apt repository ([ADR 003](../adrs/003-native-docker-engine-over-docker-desktop.md))
- clones this repo to `~/systems-playground` if it isn't there yet
- creates `$INFRA_BASE_DIR` and `$APP_BASE_DIR`
- writes a starter `~/.cloudflared/config.yml` once a tunnel exists
- downloads the Actions runner
- installs and enables every systemd unit in [boot](boot.md), skipping each one until whatever it needs exists

On a fresh machine, download the script and run it:

```bash
curl -fsSL -o bootstrap.sh https://raw.githubusercontent.com/yizhe1997/systems-playground/main/scripts/bootstrap.sh
bash bootstrap.sh; rm -f bootstrap.sh
```

The script stops with instructions at the three steps only a person can do: `cloudflared tunnel login` (a browser sign-in), `cloudflared tunnel create`, and runner registration (it needs a fresh token from GitHub). After each one, re-run the script from the clone: `cd ~/systems-playground && make bootstrap`.

OpenBao's unseal key, init and `setup.sh` stay manual, because they create the keys everything else depends on. See the [OpenBao README](../../self-host/infra/openbao/README.md).

**Check:** `docker --version` and `cloudflared --version` both print a version, and `ls ~/infra ~/apps` shows both folders.

## 2. Cloudflare tunnel

1. `cloudflared tunnel login`, then `cloudflared tunnel create <name>`. That writes a credentials JSON to `~/.cloudflared/`.
2. Re-run `make bootstrap`. It writes `~/.cloudflared/config.yml`: the tunnel id, the credentials file, the `cloudflared-sync` marker block and a catch-all 404. It never overwrites an existing file.
3. Set the repository variables `TUNNEL_NAME` and `CLOUDFLARED_SYNC_ENABLED=true` (section 3). They take effect once *Deploy Infra - Scripts* has written them to `$INFRA_BASE_DIR/.env` and `make bootstrap` has been re-run to start `cloudflared-sync.service`.

How routes get added after that is in [networking](../architecture/networking.md#public-the-cloudflare-tunnel).

**Check:** `cloudflared tunnel list` shows the tunnel, and `systemctl --user status cloudflared.service` is active.

## 3. GitHub runner and repository settings

1. Repo → **Settings → Actions → Runners → New self-hosted runner** (Linux, x64). Run the `config.sh` command it shows, in `~/actions-runner` (bootstrap has already downloaded the runner there).
2. Install it as a service so it survives reboots: `cd ~/actions-runner && sudo ./svc.sh install && sudo ./svc.sh start`. Don't use `./run.sh`: it dies with the terminal.
3. Repo → **Settings → Secrets and variables → Actions**. The variables every deploy needs:

| Variable | Example | Used for |
|---|---|---|
| `INFRA_BASE_DIR` | `/home/<you>/infra` | Where infra stacks are deployed. There's no default: a deploy fails if it is unset. |
| `APP_BASE_DIR` | `/home/<you>/apps` | Where apps are deployed. Same rule. |
| `HOST` | `example.com` | The domain every public hostname is built from |
| `TUNNEL_NAME` | `tunnel` | The tunnel `cloudflared-sync` routes through |
| `CLOUDFLARED_SYNC_ENABLED` | `true` | Turns on label-driven routing |

Optional variables (`TS_TAILNET` for Tailscale, `*_SUBDOMAIN` overrides, the `*_PUBLIC` switches, backup retention) are described where they are used: [networking](../architecture/networking.md), [backups](../operations/backups.md). GitHub *secrets* hold only what has to exist before OpenBao does, or apart from it: `OPENBAO_UNSEAL_KEY`, `RENOVATE_TOKEN`, and the optional `TS_AUTHKEY` (for OpenBao's own sidecar) and `DISCORD_WEBHOOK_INFRA_ALERTS`. Everything else lives in OpenBao ([ADR 007](../adrs/007-openbao-instead-of-infisical.md)).

A deploy also writes `HOST` into the service's own `.env` on the host. The reason: at boot, `wsl-startup.sh` runs a bare `docker compose up -d` without the GitHub variables, and the compose files refuse to render a tunnel label with an empty `HOST`. Secrets that contain a hostname (for example `NEXTAUTH_URL`) are not derived from `HOST` and must be changed by hand.

This repo is public and the runner is self-hosted. Never trigger a self-hosted job on `pull_request` ([ADR 001](../adrs/001-cicd-secrets-and-runner-trust-boundary.md)).

**Check:** the runner shows **Idle** under Settings → Actions → Runners.

## 4. First deploys

Deploy in boot order, using **Actions → <workflow> → Run workflow**:

1. *Deploy Infra - Scripts* (needs *Test Infra Scripts* green first) and *Deploy App - Scripts*
2. *Deploy Infra - OpenBao*, then finish its manual setup ([README](../../self-host/infra/openbao/README.md))
3. *Deploy Infra - Registry*
4. *Deploy Infra - LiteLLM*, before dsh: dsh joins its network
5. Everything else, in any order. A `build-*` workflow must have pushed an image before its `deploy-*` can pull it.

Then re-run `make bootstrap` once more so it enables the units whose prerequisites now exist.

**Check:** `docker ps` lists the containers, and the checks at the end of [boot](boot.md) pass. Reboot once (on WSL, reboot Windows without opening a terminal) and check again. A manual start working doesn't prove the boot chain works.

## Running on WSL2

Only for Ubuntu inside WSL2, which is what the author uses. Install it with [Microsoft's guide](https://learn.microsoft.com/en-us/windows/wsl/install), then follow the sections above as on any Ubuntu machine. These are the differences.

### Start the VM at boot

Windows doesn't start a WSL VM on its own. A Task Scheduler entry starts it at boot and keeps it alive. Once the VM is up, systemd inside it takes over. Run this in an **elevated** PowerShell:

```powershell
$action = New-ScheduledTaskAction -Execute "wsl.exe" -Argument "-d Ubuntu -- sleep infinity"
$trigger = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType S4U -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName "WSL Startup" -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force -Description "Boots the WSL2 VM at startup and keeps it alive - systemd inside Ubuntu handles startup from there."
```

| Setting | Why |
|---|---|
| `-- sleep infinity` | WSL shuts the VM down once no `wsl.exe` session is attached. Running services and containers don't count. An earlier `-- true` let the VM die about 16 seconds after boot, and the sites stayed down after a power cut until someone opened a terminal. |
| `-ExecutionTimeLimit ([TimeSpan]::Zero)` | No time limit. The default of 72 hours would kill the `sleep`, and the VM with it. |
| `-LogonType S4U` | Runs as your own account without a stored password. The distro is registered per user, so `SYSTEM` can't see it. |
| `-d Ubuntu` | The distro name from `wsl -l -v`. Change it if yours differs. |
| `-Force` | Replaces an existing task. Re-run the block to upgrade a task registered with an older version of these settings. |

**Check:** after a reboot, without opening a terminal, `Get-ScheduledTask "WSL Startup"` shows `Running`. `Ready` means `wsl.exe` has exited and nothing is keeping the VM up.

### Leftovers from Docker Desktop

If the distro used to have Docker Desktop's WSL integration, its CLI plugins may still be dangling symlinks in `/usr/local/lib/docker/cli-plugins/` (the symptom is `docker: unknown command: docker compose`). Move that folder aside (`sudo mv /usr/local/lib/docker/cli-plugins /usr/local/lib/docker/cli-plugins.bak-desktop`) and reinstall `docker-compose-plugin` with apt.

### If Tailscale is installed on Windows

WSL then gives `eth0` an MTU of 1280. The sidecars' packets no longer fit, and `*.ts.net` stalls, but only from that PC. [`wsl-startup.sh`](../../self-host/infra/scripts/wsl-startup.sh) sets the MTU back to 1500 at every boot.
