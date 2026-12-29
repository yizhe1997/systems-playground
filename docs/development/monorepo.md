# Monorepo structure

One repository holds the whole platform: the host's infra, every app, the CI that deploys them, and these docs.

```text
systems-playground/
├── self-host/
│   ├── infra/<slug>/     shared services, one folder per stack (scaffold: make new-infra)
│   │   └── scripts/      boot, shutdown, backup and restore scripts for the infra layer
│   └── apps/<slug>/      independent apps, one folder per app (scaffold: make new-app)
│       └── scripts/      the same scripts for the apps layer
├── scripts/              bootstrap.sh and the bats tests for every script
├── .github/workflows/    one build/deploy workflow per stack, tests, Renovate
├── docs/                 platform docs and ADRs (indexed in the root README)
├── renovate.json         version-update rules
└── Makefile              make help
```

What each stack is: [infra](../../self-host/infra/README.md) and [apps](../../self-host/apps/README.md). Who can reach it: [system overview](../architecture/overview.md#who-can-reach-what).

## Rules

1. **Apps are independent.** An app never imports another app's code, reads its database or calls its internals. If two apps need to talk, they use a documented API, like any outside client would.
2. **Infra is shared and app-agnostic.** A stack in `self-host/infra/` serves every app and holds no logic for one app. App-specific config lives in the app's folder (for example, Tradecraft's bucket name lives in Tradecraft's compose file, not in SeaweedFS's).
3. **Every stack runs on its own.** Its folder has its own compose file, `.env.example`, README and deploy workflow, and `docker compose up` works from that folder for local development.
4. **Same layout for parallel things.** Compose files are named `docker-compose.yml` (plus `docker-compose.override.yml` for local dev and `docker-compose.prod.yml` for the host), so the boot scripts discover them. Workflows are named `build-<layer>-<slug>.yml` / `deploy-<layer>-<slug>.yml`. Public hostnames are `<subdomain>.<HOST>`, owner-only ones `<name>.<TS_TAILNET>`. An exception is allowed only where a tool forces one, and it is written down where it happens. Current example: dsh and Tradecraft are deployed as `compose.yml`, so the boot script skips them ([boot](../setup/boot.md#not-started-at-boot)).
5. **Third-party images are pinned exactly.** Renovate bumps them ([image updates](../operations/image-updates.md)).
6. **Decisions get ADRs.** Platform-wide decisions go in [`docs/adrs/`](../adrs/), app-specific ones in `self-host/apps/<slug>/adrs/`.

## Adding an app

1. `make new-app slug=<slug> name="<Name>"`. This copies [`self-host/apps/_template/`](../../self-host/apps/_template/) and fills in the names. The template comes with empty `backend/`, `frontend/`, `contracts/`, `tests/` and `scripts/` folders; delete whichever ones the app doesn't need.
2. Fill in `README.md`, `ARCHITECTURE.md`, `docker-compose.yml` and `.env.example`.
3. Add build and deploy workflows. Copy Tradecraft's (`test-app-*` → `build-app-*` → `deploy-app-*`).
4. Decide public or owner-only ([networking](../architecture/networking.md)). Add the app to the [apps list](../../self-host/apps/README.md), the [overview](../architecture/overview.md#who-can-reach-what) and the [port map](../architecture/networking.md#host-port-map).

## Adding an infra service

1. `make new-infra slug=<slug> name="<Name>"`. This scaffolds `self-host/infra/<slug>/` and `.github/workflows/deploy-infra-<slug>.yml` (with OpenBao secrets and the fail-fast checks).
2. Fill in `docker-compose.yml`, `README.md` and `.env.example`. Pin the image.
3. The boot script discovers it automatically.
4. Add it to the [infra list](../../self-host/infra/README.md), the [overview](../architecture/overview.md#who-can-reach-what) and the [port map](../architecture/networking.md#host-port-map).

## Moving an app out

Each app is self-contained, so moving one to its own repository means moving `self-host/apps/<slug>/` and its workflows. What it uses from infra (OpenBao, the registry, SeaweedFS, the tunnel labels) is configuration, not code, so it can point at the same services or at new ones.
