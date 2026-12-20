# <infra-name>

Shared infra, used across the host. See the [system overview](../../../docs/architecture/overview.md).

## What this runs

Describe the service and why it needs to be platform-wide infra rather than a project-scoped dependency.

## Deploy

Deployed automatically by `.github/workflows/deploy-infra-<infra-slug>.yml` whenever `self-host/infra/<infra-slug>/**` changes on `main`. Also started on host boot: `self-host/infra/scripts/wsl-startup.sh` auto-discovers any `self-host/infra/*/docker-compose.yml`, so no separate registration step is needed there.
