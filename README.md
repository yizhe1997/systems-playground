# Systems Playground

A self-hosted platform for running my own apps and the infrastructure behind them. Everything it runs is defined in this repo.

<a href="docs/diagrams/system-overview.html">
  <img src="docs/diagrams/system-overview.svg" alt="System overview of the Systems Playground host." width="900" />
</a>

## What's inside

- **[Apps](self-host/apps/README.md)**: independent applications. Each one uses the shared infra and nothing from another app.
- **[Infra](self-host/infra/README.md)**: the services everything else shares, such as secrets, storage, monitoring and agent tooling.

Each README lists the current services.

## Docs

Start with the **[system overview](docs/architecture/overview.md)** for how it all works. Each service's own setup is in the README in its folder.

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
| | [Contributing](CONTRIBUTING.md) | PR, commit and docs conventions, how to write an ADR and re-render a diagram |
| Decisions | [ADRs](docs/adrs/) | Platform-wide decisions and why they were made. App ADRs live with each app |
| Diagrams | [Diagrams](docs/diagrams/) | Architecture and flow diagrams: open the HTML in a browser for pan, zoom and themes |

## Layout

```text
self-host/infra/   shared services, one folder per stack
self-host/apps/    independent apps
scripts/           host bootstrap + tests for every script
.github/workflows/ CI/CD and automation
docs/              platform docs and ADRs
```

`make help` lists the scaffolding and test targets.
