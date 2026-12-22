# Systems Playground

Chin Yi Zhe's self-hosted platform: one home server running a personal site, a trading journal and the tools behind them (secrets, storage, monitoring, design, automation and AI agents). It is all defined in this repo and deployed by GitHub Actions on every push to `main`.

<a href="docs/diagrams/system-overview.html">
  <img src="docs/diagrams/system-overview.svg" alt="System overview of the Systems Playground host." width="900" />
</a>

## What's inside

| | |
|---|---|
| **Apps** | [Portfolio](self-host/apps/portfolio/) (public site and CMS, Go + Next.js) · [Tradecraft](self-host/apps/tradecraft/) (trading journal with an MCP endpoint, Go + Next.js + Postgres) |
| **Infra** | [Infisical](self-host/infra/infisical/) secrets (moving to [OpenBao](self-host/infra/openbao/)) · [registry](self-host/infra/registry/) · [SeaweedFS](self-host/infra/seaweedfs/) S3 · [observability](self-host/infra/observability/) (Grafana, Loki, Prometheus, Tempo) · [Uptime Kuma](self-host/infra/uptime-kuma/) · [Penpot](self-host/infra/penpot/) · [n8n](self-host/infra/n8n/) · [Hindsight](self-host/infra/hindsight/) agent memory · [LiteLLM](self-host/infra/litellm/) MCP hub · [dsh](self-host/infra/dsh/) isolated agent harness |
| **Host** | WSL2 Ubuntu with native Docker Engine, booted by systemd. No open ports: public services go through a Cloudflare tunnel, owner-only ones through Tailscale. |
| **Delivery** | One workflow per stack on a self-hosted runner. Secrets come from Infisical at deploy time. Renovate opens PRs for version updates. Nightly backups per layer. |

## Docs

Start with the **[system overview](docs/architecture/overview.md)**. Each service's own setup is in the README in its folder (linked above).

| Area | Doc | Covers |
|---|---|---|
| Architecture | [Overview](docs/architecture/overview.md) | The two layers, every service and its address, the deploy flow, backups |
| | [Networking](docs/architecture/networking.md) | The Cloudflare tunnel, Tailscale sidecars, the public switches, the host port map |
| Setup | [Host setup](docs/setup/host-setup.md) | Building the host from a fresh Ubuntu machine: bootstrap, tunnel, runner, repository variables |
| | [Boot](docs/setup/boot.md) | The systemd units that start everything, and what to check after a reboot |
| Operations | [Deploys](docs/operations/deploys.md) | Every workflow and its trigger, and the rules for adding one |
| | [Image updates](docs/operations/image-updates.md) | Renovate, the Dependency Dashboard, how to review an update PR |
| | [Backups](docs/operations/backups.md) | Nightly backups, Backup Now, restoring a database |
| | [Troubleshooting](docs/operations/troubleshooting.md) | Known failures and their fixes |
| Development | [Monorepo structure](docs/development/monorepo.md) | Layout, rules, adding an app or an infra service |
| | [Local development](docs/development/local-dev.md) | Running stacks locally, tests, hooks |
| | [Contributing](CONTRIBUTING.md) | PR, commit and docs conventions |

**Decisions.** Platform-wide ADRs are in [`docs/adrs/`](docs/adrs/), and app ADRs live with each app. ADRs record what was decided at the time. When a decision changes, write a new ADR that supersedes the old one, and leave the old one as it was.

**Diagrams.** [`docs/diagrams/`](docs/diagrams/) holds standalone HTML diagrams made with [archify](https://github.com/tt-a1i/archify): open one in a browser for pan, zoom and themes. Most have an SVG or PNG for inline use. Newer ones keep their source as `<name>.archify.json`. To re-render one, run `archify finalize <type> <name>.archify.json <name>.html`, then `export-svg.mjs`.

## Layout

```text
self-host/infra/   shared services, one folder per stack
self-host/apps/    independent apps
scripts/           host bootstrap + tests for every script
.github/workflows/ build, deploy, test, Renovate
docs/              platform docs and ADRs
```

`make help` lists the scaffolding and test targets.
