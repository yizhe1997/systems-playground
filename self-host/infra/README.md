# Infra Workspace

Platform-wide infrastructure — shared across everything on the host, unlike `self-host/apps/`, which holds independently scoped showcase projects. Runs continuously; started/stopped as a group by `scripts/wsl-startup.sh` / `wsl-shutdown.sh`.

**Image updates:** every third-party image is pinned to an exact version, and Renovate ([`renovate.json`](../../renovate.json)) opens a PR when a newer one is out. Merging it runs that service's normal deploy workflow. Don't use floating tags like `:latest` or `:2` for third-party images, since Renovate can't bump those. See [DEPLOYMENT.md](../../docs/DEPLOYMENT.md#image-updates).

## Current Services

- **`uptime-kuma/`** — uptime monitoring.
- **`seaweedfs/`** — self-hosted S3-compatible object store (SeaweedFS `weed mini`) with a built-in admin UI; the shared file store (portfolio resumes, Tradecraft images). Replaced Filebrowser. See [`seaweedfs/README.md`](seaweedfs/README.md).
- **`n8n/`** — automation.
- **`infisical/`** — self-hosted secrets manager; every deploy workflow fetches its secrets from here at deploy time.
- **`registry/`** — self-hosted Docker image registry (`registry:2`), replaces Docker Hub for every build/deploy workflow.
- **`observability/`** — self-hosted logs/metrics/dashboards (Loki, Promtail, Prometheus, cAdvisor, node-exporter, Grafana) — phase 1 of a planned full LGTM stack, scoped to infra/host debugging first.
- **`dsh/`** — self-hosted DeepSeek Harness agent: an isolated stack (harness, key-injecting LLM gateway, egress proxy) that never holds its own API keys. Not started by the boot script; see [`dsh/README.md`](dsh/README.md) and [ADR 004](../../docs/adrs/004-dsh-isolation-and-access.md).
- **`hindsight/`** — self-hosted agent memory service (Hindsight + pgvector Postgres): one API/MCP endpoint that Claude Code on any machine and the DeepSeek harness share. Secrets from Infisical; see [`hindsight/README.md`](hindsight/README.md).
- **`scripts/`** — `wsl-startup.sh` / `wsl-shutdown.sh` / `wsl-backup.sh`, deployed to `~/infra/` on the host. See [`scripts/README.md`](scripts/README.md) for what each does and, importantly, how to restore from a backup.
- **`_template/`** — starter template for a new infra service.

## Adding an Infra Service

```bash
make new-infra slug=<infra-slug> name="<Infra Name>"
```

This scaffolds `self-host/infra/<infra-slug>/` and a matching `.github/workflows/deploy-infra-<infra-slug>.yml`. For the full procedure and rules, see [`docs/MONOREPO_GUIDE.md`](../../docs/MONOREPO_GUIDE.md) and [`CONTRIBUTING.md`](../../CONTRIBUTING.md) — this file is just an index.
