# Infra

Shared services. Each folder is one Compose stack with its own deploy workflow. Everything here is started at boot by [`scripts/wsl-startup.sh`](scripts/wsl-startup.sh), the registry first. What each one is and who can reach it: [system overview](../../docs/architecture/overview.md).

| Folder | What it is |
|---|---|
| [`openbao/`](openbao/README.md) | Secrets manager. Deploys read every secret from it ([ADR 007](../../docs/adrs/007-openbao-instead-of-infisical.md)) |
| [`registry/`](registry/README.md) | Docker registry for the images CI builds |
| [`seaweedfs/`](seaweedfs/README.md) | Shared S3 object store |
| [`observability/`](observability/README.md) | Grafana, Loki, Promtail, Prometheus, Tempo, cAdvisor, node-exporter |
| [`uptime-kuma/`](uptime-kuma/README.md) | Uptime checks and the public status page |
| [`health-proxy/`](health-proxy/README.md) | Publishes up/down for the owner-only services, for a monitor outside the host |
| [`penpot/`](penpot/README.md) | Design tool |
| [`n8n/`](n8n/README.md) | Workflow automation |
| [`hindsight/`](hindsight/README.md) | Agent memory (API + MCP) shared by every coding agent |
| [`litellm/`](litellm/README.md) | MCP hub: holds the tool tokens, gives each client a scoped key |
| [`dsh/`](dsh/README.md) | Isolated agent harness. Not started by the boot script ([ADR 004](../../docs/adrs/004-dsh-isolation-and-access.md)). |
| [`scripts/`](scripts/README.md) | Boot, shutdown, backup, restore and tunnel-sync scripts, deployed to `~/infra/` |
| `_template/` | Scaffold for `make new-infra` |

Third-party images are pinned to exact versions, and Renovate opens PRs to bump them ([image updates](../../docs/operations/image-updates.md)). To add a service, see [monorepo structure](../../docs/development/monorepo.md#adding-an-infra-service).
