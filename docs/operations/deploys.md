# Deploys

Deploying is merging to `main`. Every stack has its own workflow, and the only thing that triggers it is a change to that stack's own files. Deploy workflows run on the self-hosted runner on the host. They don't `git pull`: each run checks out the repo, copies the stack's compose files to `$INFRA_BASE_DIR/<slug>/` or `$APP_BASE_DIR/<slug>/`, and runs `docker compose pull && up -d` under `bao-run.py`, so the containers get their secrets from OpenBao ([ADR 007](../adrs/007-openbao-instead-of-infisical.md)).

Docs changes deploy nothing: every workflow that watches a folder ignores its `.md` files. The two exceptions aren't really docs: the portfolio's legal pages (`frontend/src/content/`), and Tradecraft's `docs/domain.md`, which a test compares with the app.

## Workflows

All of them live in [`.github/workflows/`](../../.github/workflows/). Most can also be started by hand from **Actions → <name> → Run workflow**.

**Build** (self-hosted runner, push the image to the registry as `:latest`):

| Workflow | Runs when |
|---|---|
| Build and Push Backend / Frontend | `self-host/apps/portfolio/backend/**` or `frontend/**` changes |
| Build and Push Tradecraft | *Test Tradecraft* passes on `main` |
| Build and Push n8n | `self-host/infra/n8n/**` changes (the image adds one npm package to the pinned n8n base) |
| Build and Push dsh | `self-host/infra/dsh/**` changes |

**Deploy** (self-hosted runner):

| Workflow | Runs when |
|---|---|
| Deploy App - Portfolio | A portfolio build finishes, or its compose files change |
| Deploy App - Tradecraft | *Build and Push Tradecraft* finishes. Lands as `compose.yml`, like dsh. |
| Deploy App - ezBookkeeping | Its compose files change (third-party image, so no build) |
| Deploy Infra - n8n | *Build and Push n8n* finishes |
| Deploy Infra - dsh | *Build and Push dsh* finishes. The compose file lands as `compose.yml`, so the boot script skips it ([dsh README](../../self-host/infra/dsh/README.md)). |
| Deploy Infra - Health Proxy, Hindsight, LiteLLM, OpenBao, Observability, Penpot, Registry, SeaweedFS | That stack's folder changes. Hindsight also ignores its diagrams. Observability also reloads or restarts whichever services' config changed. |
| Deploy Infra - Scripts / Deploy App - Scripts | *Test Infra Scripts* / *Test Apps Scripts* pass on `main`. These copy the boot, backup and restore scripts to the host. |

**Test** (GitHub-hosted runner; these also run on pull requests, which is safe because they never touch the host):

| Workflow | Covers |
|---|---|
| Test Infra Scripts | `wsl-startup.sh`, `wsl-shutdown.sh`, `wsl-backup.sh`, `pg-restore.sh` and `cloudflared-sync.sh` for infra (bats) |
| Test Apps Scripts | The apps layer's scripts (bats) |
| Test Health Proxy | The `health-proxy` stack, run for real as a throwaway project (bats). Skipped locally under Docker Desktop. |
| Test AI Server Power | The [`ai-server-power`](../../self-host/infra/ai-server-power/README.md) script, with every command that touches the machine replaced by a stub (bats) |
| Test Bootstrap Script | `scripts/bootstrap.sh` (bats) |
| Test Tradecraft | Tradecraft's Go and frontend tests |

**Manual and scheduled:**

| Workflow | What it does |
|---|---|
| Backup Now | Runs a backup on the host now, optionally Postgres only ([backups](backups.md)) |
| dsh - Send Launch Link | Posts dsh's launch link to a private Discord webhook, masked in the log |
| Renovate | Every 6 hours on a GitHub-hosted runner: opens version PRs ([image updates](image-updates.md)) |

The script tests run locally with `make test`. bats is a git submodule, so run `git submodule update --init --recursive` once first. The pre-push hook runs it whenever a push touches the tested scripts.

## Rules for a new workflow

- Never put a self-hosted job on `pull_request` or `pull_request_target`. Only `push`, `workflow_run` and `workflow_dispatch` may reach the host ([ADR 001](../adrs/001-cicd-secrets-and-runner-trust-boundary.md)).
- Fail fast on a missing `INFRA_BASE_DIR` / `APP_BASE_DIR` / `HOST`. Don't fall back to a default.
- Read secrets from OpenBao: wrap the deploy in `python3 "$GITHUB_WORKSPACE/self-host/infra/openbao/bao-run.py" --` and give the workflow `permissions: id-token: write` (the [template](../../self-host/infra/_template/deploy-workflow.yml.template) does both). Don't add GitHub secrets unless the value has to exist before OpenBao does.
- Ignore docs: after a `<folder>/**` path, add `!<folder>/**/*.md`.
- `make new-infra` scaffolds a deploy workflow that already follows these rules.

## When the host was off

A job queued while the host is off runs as soon as the runner reconnects. GitHub cancels queued jobs after 24 hours, so after a longer outage, re-run the deploys you need by hand. A deploy that fails on a Docker Hub TLS timeout usually passes on a re-run.
