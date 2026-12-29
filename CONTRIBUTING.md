# Contributing to Systems Playground

Thanks for contributing 👋

This repo holds a self-hosted platform: shared infra and independent apps. This file covers PR, commit and docs conventions. How to run things is in [local development](docs/development/local-dev.md); how to add an app or an infra service is in [monorepo structure](docs/development/monorepo.md).

## What can I contribute?

- Infra (`self-host/infra/`), scripts, workflows and docs
- Apps under `self-host/apps/`
- Bug fixes, tests, and documentation improvements

## Branch and PR expectations

- Keep PRs small and focused.
- Use clear commit messages that explain intent.
- Include test notes in PR description (what was tested, where).
- If architecture decisions change, add/update an ADR: platform/monorepo-wide decisions go in [`docs/adrs/`](docs/adrs/), project-specific decisions go in `self-host/apps/<slug>/adrs/`.
- Keep apps independent of each other: see the [rules](docs/development/monorepo.md#rules).

## Coding and architecture standards

- Prefer clear interfaces and stable contracts over convenience imports.
- Keep changes backward-compatible unless explicitly coordinated.
- Pin third-party images to exact versions; Renovate bumps them.

## Documentation standards

- Where docs go: platform-wide docs go in `docs/<architecture|setup|operations|development>/` and are listed in the [root README](README.md#docs). A service's own setup and operation goes in the README next to its compose file. Don't explain the same thing in both: link instead.
- Change docs in the same commit as the code they describe. A new service gets a row in its layer's list ([infra](self-host/infra/README.md) or [apps](self-host/apps/README.md)), the [overview](docs/architecture/overview.md#who-can-reach-what) and the [port map](docs/architecture/networking.md#host-port-map).
- Use tables for structured, service-by-service, or per-item information (name, required?, used-by, fallback). Reserve prose for genuinely narrative content — why a decision was made, trade-offs weighed.
- Use real markdown links (`[label](path)`) for anything linkable — another doc, an ADR, a workflow, a script. Not bare backtick paths.
- Don't hardcode a list (services, workflows, directories) or a volatile value (port, hostname) that duplicates a file that already defines it — link to that file, or verify against the current repo state before writing it down. Duplicated facts are a second place to go stale.
- **ADRs record what was decided at the time.** When a decision changes, write a new ADR that supersedes the old one. Leave the old one as it was, except its Status line, which changes to point to the new ADR (e.g. `Superseded by ADR 007`).
- **Diagrams** in [`docs/diagrams/`](docs/diagrams/) are standalone HTML made with [archify](https://github.com/tt-a1i/archify). Most have an SVG or PNG for inline use, and newer ones keep their source as `<name>.archify.json`. To re-render one, run `archify finalize <type> <name>.archify.json <name>.html`, then `export-svg.mjs`.
- Use a Mermaid diagram (fenced ` ```mermaid ` block) only for genuinely branching, sequential, or hierarchical content — not as decoration.
- Write for any Ubuntu host. Don't describe the author's own machine: say "the host", and keep WSL2-only steps in [Running on WSL2](docs/setup/host-setup.md#running-on-wsl2).

## Security and secrets

- Never commit real secrets.
- Commit only safe placeholders in `.env.example`.
- Treat anything under admin/auth/proxy paths as security-sensitive and review accordingly.
- This repo is public with a self-hosted Actions runner attached — see [ADR 001](docs/adrs/001-cicd-secrets-and-runner-trust-boundary.md) before adding any workflow that runs on the self-hosted runner. In short: never trigger a self-hosted job on `pull_request`.

## Need help?

Open a draft PR early with context and assumptions. Early feedback beats late rewrites.
