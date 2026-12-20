# Local development

Every stack runs locally with Docker and nothing else. Go, Node and Postgres all run in containers. There is no root compose file: work inside the folder of the stack you're changing.

## Apps

```bash
cd self-host/apps/<slug>
cp .env.example .env        # where the app has one; fill in the values its README lists
docker compose up --build -d
docker compose logs -f
docker compose down
```

`docker-compose.override.yml` loads automatically and builds from source. The host instead uses `docker-compose.prod.yml`, which pulls images from the registry ([deploys](../operations/deploys.md)).

| App | Local URLs | Details |
|---|---|---|
| Portfolio | frontend http://localhost:8086, API http://localhost:8085/health | [README](../../self-host/apps/portfolio/README.md) |
| Tradecraft | web http://127.0.0.1:3101, API http://127.0.0.1:8081/health | [README](../../self-host/apps/tradecraft/README.md) |

## Infra stacks

Most infra stacks need secrets, and on the host they get them from Infisical at deploy time. To try a change locally, run the stack from its folder with a `.env` built from its `.env.example`. Or check the config without starting anything, using the image's own checker (for example `promtool check config`). Run render checks (`docker compose config`) against dummy values in a scratch folder, never a real `.env`: the output contains the resolved secrets.

## Tests and hooks

| What | Command | Also runs |
|---|---|---|
| Boot, backup, restore, tunnel-sync and bootstrap scripts | `make test` (run `git submodule update --init --recursive` once first, for bats) | On push, for changed scripts (pre-push hook), and in CI |
| Tradecraft | see its README | *Test Tradecraft* in CI |
| Portfolio frontend | `npm run build` in `frontend/` | Pre-commit hook, when the frontend is staged |

The hooks live in `.husky/`. CI for scripts and Tradecraft also runs on pull requests, on GitHub-hosted runners.

## Before you push

Pushing to `main` deploys whatever changed ([deploys](../operations/deploys.md)). For infra changes there is no CI that starts the container, so start it yourself first: run the new image against the real config file.
