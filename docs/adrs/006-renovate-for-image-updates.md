# ADR 006: Self-Hosted Renovate Instead of Watchtower for Image Updates

**Date:** 2026-12-20
**Status:** Accepted

### Context
Watchtower watched labelled containers and pulled a newer image whenever one appeared under the same tag. That had three problems:

- **It never moved a pinned version.** A tag like `grafana/grafana:11.6.0` never gets a newer image under it, so the most important services (the pinned, stateful ones) never got updates. Only floating tags (`:latest`, `:2`) moved, and with no record of what changed or when.
- **It did nothing for our own images.** The `deploy-*` workflows already pull those after CI builds them.
- **Updates happened silently on the host.** There was no review, no diff and no simple revert, and an upgrade that migrates a database can't be undone.

### Options Considered
1. **Keep Watchtower.** No work, but it keeps all three problems.
2. **Dependabot.** Built into GitHub, but its grouping and auto-merge rules are weaker than Renovate's, and it doesn't cover the custom version pins (dsh's npm version).
3. **Renovate, Mend's hosted app.** Full features, but the app gets write access to `main`. With auto-merge on, a third party can merge and so start deploy jobs on the self-hosted runner. That crosses the trust boundary in [ADR 001](./001-cicd-secrets-and-runner-trust-boundary.md). While it was briefly installed, it auto-merged a Tailscale patch, and that merge deployed to the host.
4. **Renovate (open source, AGPL-3.0) as our own scheduled workflow.** Chosen.

### Decision
1. **Every third-party image is pinned to an exact version.** No `:latest` or major-only tags, because Renovate can't bump those.
2. **[`renovate.yml`](../../.github/workflows/renovate.yml) runs Renovate every 6 hours on a GitHub-hosted runner** with a fine-grained token scoped to this repo. The token is the `RENOVATE_TOKEN` secret, not `GITHUB_TOKEN`, because GitHub runs no workflows for pushes made with `GITHUB_TOKEN`, so merges would not deploy. Nothing runs on the host, and no outside account is involved.
3. **A merged PR deploys through the existing `deploy-*` workflow.** There is one deploy path for every change.
4. **Rules in [`renovate.json`](../../renovate.json):** a release must be 3 days old. Only patch bumps of a few stateless images merge on their own. Stateful services get a `stateful` label and are always reviewed. Postgres majors need approval on the Dependency Dashboard. GitHub Actions come as one PR and are always reviewed.

### Consequences
**Positive:**
- Every version change is a PR with release notes, a diff and a one-commit revert.
- Pinned services get updates, and the dangerous ones wait for a person.
- Action versions and dsh's npm pin are covered by the same mechanism.

**Negative / accepted tradeoffs:**
- **No CI on infra PRs.** Merging deploys, so a bad update reaches the host. Patch auto-merge is limited to stateless images for that reason, and everything else is checked by hand ([image updates](../operations/image-updates.md#reviewing-an-update-pr)).
- **The token expires.** When it does, Renovate runs fail in the Actions tab until it is replaced.
- **Floating patch tags (`postgres:15`, `redis:8-alpine`) only get a new patch** when the container is recreated.
- **App dependencies (npm, Go) and the host OS** are not covered.
