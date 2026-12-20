# Image updates

Nothing on the host updates itself. There are two paths:

*   **Our own images** (portfolio, tradecraft, n8n, dsh): a `build-*` workflow pushes `:latest` to the registry, then the matching `deploy-*` workflow runs `docker compose pull && up -d`.
*   **Third-party images** are pinned to exact versions in the compose files and Dockerfiles. Renovate ([`renovate.json`](../../renovate.json)) opens a PR for each newer version. Merging it triggers the service's deploy workflow like any other change. Patch bumps of a few stateless images (tailscale, the exporters, mailpit, mcp-grafana, registry, uptime-kuma, redis) merge on their own. Stateful and secret-holding services (hindsight, seaweedfs, infisical, litellm, postgres) are labelled `stateful` and always wait for review. A Postgres major bump only gets a PR once you approve it on Renovate's Dependency Dashboard issue, because it needs a dump/restore or `pg_upgrade`, not just a tag change.
*   **GitHub Actions versions** (`uses:` lines in `.github/workflows/`) come as one grouped PR and always wait for review, since the workflows run on the self-hosted runner.
*   **dsh's npm version** (`ARG DSH_VERSION` in `self-host/infra/dsh/Dockerfile`) gets a PR too. It always waits for review: `DSH_DEPS_BEFORE` and `patch-remote-settings.js` usually have to move with it.

Not covered, update these by hand:

*   App code dependencies: npm (`package.json` files) and Go modules (`go.mod`).
*   Patches published under a floating tag such as `postgres:15`, `redis:8-alpine` or `node:26-alpine`. Renovate proposes the next minor or major, but a patch under the same tag only arrives when the service is rebuilt or recreated.
*   The host itself: Ubuntu packages, Docker Engine, the Infisical CLI.

There is no Renovate web UI. The **Dependency Dashboard** issue is the control panel: it lists every pending, open and held update, with checkboxes to approve, retry or rebase one. Each run's log is in **Actions → Renovate**.

Renovate runs as our own scheduled workflow ([`renovate.yml`](../../.github/workflows/renovate.yml), every 6 hours on a GitHub-hosted runner), not Mend's hosted app, so no outside account or service is involved. After ticking a box on the Dependency Dashboard, run **Actions → Renovate → Run workflow** if you don't want to wait for the next scheduled run. One-time setup:

1.  GitHub → **Settings → Developer settings → Personal access tokens → Fine-grained tokens → Generate new token**. Resource owner: you. Repository access: **Only select repositories → `systems-playground`**. Set an expiry you'll remember to renew; when it expires, Renovate runs start failing in the Actions tab.
2.  Repository permissions, all **Read and write**: **Contents**, **Pull requests**, **Issues**, **Commit statuses**, **Workflows** (needed to bump action versions in `.github/workflows/`). Metadata (read) is added automatically. Leave everything else at No access.
3.  Repo → **Settings → Secrets and variables → Actions → New repository secret**, name `RENOVATE_TOKEN`, and paste the token there.
4.  **Actions → Renovate → Run workflow** once. It should finish green and open a **Dependency Dashboard** issue.

Watchtower used to do this job. Why it was replaced: [ADR 006](../adrs/006-renovate-for-image-updates.md).


## Reading the Dependency Dashboard

| Section | Means |
|---|---|
| *Pending Status Checks* | The release is younger than 3 days (`minimumReleaseAge`). The PR opens once it is old enough. |
| *Pending Approval* | Held until you tick it (Postgres majors). |
| *Open* | A PR exists. |
| *Rate-Limited* / *Errored* | Tick to retry, then run the workflow. |

## Reviewing an update PR

Renovate PRs have no CI for infra. Merging one deploys it, so check it first:

1. **Read the release notes** from the PR body for anything between the old and the new version. For a major, look for removed config keys, data migrations and whether you can downgrade.
2. **Run the new image against the real config** before merging, for example `docker run --rm -v "$PWD/self-host/infra/observability/tempo.yaml:/etc/tempo.yaml" grafana/tempo:<new> -config.file=/etc/tempo.yaml`, or the tool's own config check (`promtool check config`). A config that fails here fails on the host.
3. **Check for data migrations.** If the service migrates its database or storage forward (Grafana, Tempo, Infisical, Hindsight, Postgres), take a backup first: Actions → **Backup Now** with *Postgres dumps only* is a few seconds ([backups](backups.md)).
4. **Merge, then watch the deploy** in Actions and the container's health on the host (`docker ps`, `docker logs <container>`). To roll back, revert the merge commit. Rolling back only restores the old tag. It doesn't undo a data migration, so restore from the backup in that case.
