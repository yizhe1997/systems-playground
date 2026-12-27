# System overview

One machine runs everything in this repo: a Windows mini PC with Ubuntu under WSL2 and a native Docker Engine ("the host"). Every service is a Docker Compose stack. GitHub Actions deploys each one through a runner that is installed on the host. Nothing on the host is reached through an open router port.

<a href="../diagrams/system-overview.html">
  <img src="../diagrams/system-overview.svg" alt="System overview: visitors reach public services through the Cloudflare tunnel, the owner's devices reach owner-only services over Tailscale, GitHub Actions deploys through the self-hosted runner, and Renovate opens version PRs from a GitHub-hosted runner." width="900" />
</a>

*Open the HTML for the interactive version.*

## Two layers

| Layer | In the repo | On the host | What lives there |
|---|---|---|---|
| **infra** | [`self-host/infra/`](../../self-host/infra/) | `$INFRA_BASE_DIR` (`~/infra`) | Services that everything else shares: secrets, the image registry, storage, monitoring, the agent tooling. Always on. |
| **apps** | [`self-host/apps/`](../../self-host/apps/) | `$APP_BASE_DIR` (`~/apps`) | Independent applications. Each one uses the infra and nothing from another app. |

At boot, systemd starts the infra layer and then the apps layer ([boot](../setup/boot.md)). Within infra, the registry starts first, because other services pull their images from it.

## How traffic gets in

There are two doors. A service uses one or the other, and that choice sits in its own compose file ([networking](networking.md)):

- **Public: the Cloudflare tunnel.** `cloudflared` runs on the host and keeps an outbound connection to Cloudflare. A service is public when its compose file has a `cloudflare.tunnel.hostname` label. [`cloudflared-sync.sh`](../../self-host/infra/scripts/cloudflared-sync.sh) turns that label into a route and a DNS record under `HOST`.
- **Owner-only: Tailscale.** The service gets a `tailscale/tailscale` sidecar container. The sidecar joins the owner's tailnet as its own device and serves HTTPS to tailnet devices only ([ADR 005](../adrs/005-tailscale-for-owner-only-services.md)). The service has no public hostname at all.

## What runs, and who can reach it

| Service | Folder | What it does | Reached at |
|---|---|---|---|
| Portfolio | [`apps/portfolio`](../../self-host/apps/portfolio/) | Public personal site with a CMS admin and resume requests | **Public:** `portfolio.<HOST>`, API `portfolio-api.<HOST>` |
| Tradecraft | [`apps/tradecraft`](../../self-host/apps/tradecraft/) | Trading journal, with an MCP endpoint for agents | **Public:** `tradecraft.<HOST>` (has its own sign-in) |
| ezBookkeeping | [`apps/ezbookkeeping`](../../self-host/apps/ezbookkeeping/) | Expense tracking from receipt photos, with an MCP endpoint for agents | Tailnet: `ezbookkeeping` |
| Uptime Kuma | [`infra/uptime-kuma`](../../self-host/infra/uptime-kuma/) | Uptime checks and a status page | **Public:** `kuma.<HOST>` |
| Health proxy | [`infra/health-proxy`](../../self-host/infra/health-proxy/) | Tells an outside monitor whether the owner-only services are up | **Public:** `health.<HOST>`, behind a secret path |
| SeaweedFS | [`infra/seaweedfs`](../../self-host/infra/seaweedfs/) | Shared S3 object store (portfolio resumes, Tradecraft images) | **Public:** S3 API `s3.<HOST>` (keyed). Admin UI: tailnet `s3-admin` |
| Hindsight | [`infra/hindsight`](../../self-host/infra/hindsight/) | Agent memory shared by every coding agent | **Public:** API and MCP `memory.<HOST>` (keyed). Control Plane UI: tailnet `memory-ui` |
| dsh | [`infra/dsh`](../../self-host/infra/dsh/) | An isolated AI agent harness | Tailnet: `dsh` |
| LiteLLM | [`infra/litellm`](../../self-host/infra/litellm/) | The MCP hub that holds tool tokens; each client gets a scoped key | Tailnet: `litellm` |
| OpenBao | [`infra/openbao`](../../self-host/infra/openbao/) | Secrets manager. Deploys read every secret from it, and it rotates them weekly | Tailnet: `openbao` |
| Observability | [`infra/observability`](../../self-host/infra/observability/) | Logs (Loki, Promtail), metrics (Prometheus, cAdvisor, node-exporter), traces (Tempo), Grafana | Tailnet: `grafana` |
| Penpot | [`infra/penpot`](../../self-host/infra/penpot/) | Design tool (open-source Figma alternative) | Tailnet: `penpot` |
| n8n | [`infra/n8n`](../../self-host/infra/n8n/) | Workflow automation | Tailnet: `n8n` |
| Registry | [`infra/registry`](../../self-host/infra/registry/) | Docker registry for the images CI builds | Host only: `localhost:5000` |

Tailnet names are `<name>.<TS_TAILNET>`, e.g. `grafana.tail1234.ts.net`. Grafana, Penpot, n8n and the SeaweedFS admin UI have their own logins, so they can also be made public, each with its own switch (`GRAFANA_PUBLIC=true` and so on, [networking](networking.md#optional-public-switches)). dsh, LiteLLM, the Hindsight UI and OpenBao have no such switch.

Hindsight's language models are not on this host. They run on a separate GPU machine on the LAN ([Hindsight README](../../self-host/infra/hindsight/README.md)).

## How a change reaches the host

<a href="../diagrams/change-to-deploy.html">
  <img src="../diagrams/change-to-deploy.svg" alt="Change to deploy: a push to main runs build and deploy workflows on the self-hosted runner; Renovate opens version PRs that deploy the same way once merged." width="900" />
</a>

1. **A push to `main`.** Every service has its own `deploy-*` workflow, and each one runs only when its own folder changes. Services built from this repo (portfolio, Tradecraft, n8n, dsh) first go through a `build-*` workflow, which pushes an image to the registry. Both kinds run on the host's runner ([deploys](../operations/deploys.md)).
2. **Secrets at deploy time.** The workflow signs in to OpenBao with the job's GitHub OIDC token and runs `docker compose up` under `bao-run.py`, so secrets are never committed and live only in the running containers' environment. A weekly scheduled run of the same workflow rotates them first ([ADR 007](../adrs/007-openbao-instead-of-infisical.md)).
3. **Version bumps.** Third-party images are pinned to exact versions. Renovate runs every 6 hours on a GitHub-hosted runner and opens a PR for each new version. Merging that PR deploys it like any other change ([image updates](../operations/image-updates.md)).

The runner never runs a `pull_request` workflow. This repo is public, and a fork's PR must never get to run code on the host ([ADR 001](../adrs/001-cicd-secrets-and-runner-trust-boundary.md)).

## Data and backups

Each stateful service keeps its data in named Docker volumes. Every night, each layer's `wsl-backup.sh` dumps every Postgres database and tars the other volumes into `backups/<timestamp>/` on the host. Backups stay on the same machine, so a dead disk loses them too ([backups](../operations/backups.md)).

## Decisions behind this

| ADR | Decision |
|---|---|
| [001](../adrs/001-cicd-secrets-and-runner-trust-boundary.md) | A self-hosted runner on a public repo: what may trigger it |
| [002](../adrs/002-infisical-secret-injection.md) | Secrets come from a self-hosted manager at deploy time, not from `.env` files (Infisical; superseded by 007) |
| [003](../adrs/003-native-docker-engine-over-docker-desktop.md) | Native Docker Engine inside WSL2, not Docker Desktop |
| [004](../adrs/004-dsh-isolation-and-access.md) | How the dsh agent harness is isolated and kept away from API keys |
| [005](../adrs/005-tailscale-for-owner-only-services.md) | Owner-only services move off the internet onto Tailscale |
| [006](../adrs/006-renovate-for-image-updates.md) | Self-hosted Renovate PRs replace Watchtower |
| [007](../adrs/007-openbao-instead-of-infisical.md) | OpenBao replaces Infisical, so secrets can rotate on a schedule |

Each app keeps its own ADRs in its folder, for example [`apps/portfolio/adrs/`](../../self-host/apps/portfolio/adrs/).
