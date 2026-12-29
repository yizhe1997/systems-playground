# System overview

Everything in this repo runs on one Ubuntu machine ("the host"). Every service is a Docker Compose stack, and GitHub Actions deploys each one through a runner installed on the host. No router port is open.

> [!NOTE]
> The author runs this on Ubuntu inside WSL2. Nothing here needs WSL. The few extra steps for it are in [Running on WSL2](../setup/host-setup.md#running-on-wsl2).

<a href="../diagrams/system-overview.html">
  <img src="../diagrams/system-overview.svg" alt="System overview: visitors reach public services through the Cloudflare tunnel, the owner's devices can reach owner-only services over Tailscale, GitHub Actions deploys through the self-hosted runner, and Renovate opens version PRs from a GitHub-hosted runner." width="900" />
</a>

*Open the HTML for the interactive version.*

## Two layers

| Layer | In the repo | On the host | What lives there |
|---|---|---|---|
| **infra** | [`self-host/infra/`](../../self-host/infra/README.md) | `$INFRA_BASE_DIR` (`~/infra`) | Services that everything else shares |
| **apps** | [`self-host/apps/`](../../self-host/apps/README.md) | `$APP_BASE_DIR` (`~/apps`) | Independent applications. Each one uses the infra and nothing from another app. |

The README in each folder says what every service is. systemd starts infra first, then apps ([boot](../setup/boot.md)).

## Who can reach what

A service is either public, through the Cloudflare tunnel, or owner-only. Owner-only services always answer on the host itself. Tailscale is an optional way to reach them from your other devices too. How each path works, and what changes without Tailscale: [networking](networking.md).

| Service | Public | Owner-only (tailnet name) |
|---|---|---|
| Portfolio | `portfolio.<HOST>`, API `portfolio-api.<HOST>` | |
| Tradecraft | `tradecraft.<HOST>` (has its own sign-in) | |
| ezBookkeeping | | `ezbookkeeping` |
| Health proxy | `health.<HOST>`, behind a secret path | |
| SeaweedFS | S3 API `s3.<HOST>` (keyed) | Admin UI `s3-admin` |
| Hindsight | API and MCP `memory.<HOST>` (keyed) | Control Plane UI `memory-ui` |
| dsh | | `dsh` |
| LiteLLM | | `litellm` |
| OpenBao | | `openbao` |
| Observability | | Grafana `grafana` |
| Penpot | | `penpot` |
| n8n | | `n8n` |
| Registry | | Host only, no tailnet name |

A tailnet name is short for `<name>.<TS_TAILNET>`, e.g. `grafana.tail1234.ts.net`. The host ports are in the [port map](networking.md#host-port-map). Some owner-only services can be [made public](networking.md#optional-public-switches).

## How a change reaches the host

<a href="../diagrams/change-to-deploy.html">
  <img src="../diagrams/change-to-deploy.svg" alt="Change to deploy: a push to main runs build and deploy workflows on the self-hosted runner; Renovate opens version PRs that deploy the same way once merged." width="900" />
</a>

- **Deploys:** a push to `main` deploys only the stacks whose files changed ([deploys](../operations/deploys.md)).
- **Secrets:** each deploy reads them from OpenBao, so none are committed ([OpenBao](../../self-host/infra/openbao/README.md)).
- **Version bumps:** Renovate opens a PR for each new version, and merging it deploys it ([image updates](../operations/image-updates.md)).

Data lives in Docker volumes, backed up every night ([backups](../operations/backups.md)).

## Decisions behind this

| ADR | Decision |
|---|---|
| [001](../adrs/001-cicd-secrets-and-runner-trust-boundary.md) | A self-hosted runner on a public repo: what may trigger it |
| [002](../adrs/002-infisical-secret-injection.md) | Secrets come from a self-hosted manager at deploy time, not from `.env` files (Infisical; superseded by 007) |
| [003](../adrs/003-native-docker-engine-over-docker-desktop.md) | Native Docker Engine, not Docker Desktop |
| [004](../adrs/004-dsh-isolation-and-access.md) | How the dsh agent harness is isolated and kept away from API keys |
| [005](../adrs/005-tailscale-for-owner-only-services.md) | Owner-only services move off the internet onto Tailscale |
| [006](../adrs/006-renovate-for-image-updates.md) | Self-hosted Renovate PRs replace Watchtower |
| [007](../adrs/007-openbao-instead-of-infisical.md) | OpenBao replaces Infisical, so secrets can rotate on a schedule |

Each app keeps its own ADRs in its folder, for example [`apps/portfolio/adrs/`](../../self-host/apps/portfolio/adrs/).
