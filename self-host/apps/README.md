# Apps

Independent applications. Each one uses the shared infra (OpenBao, the registry, SeaweedFS, the tunnel, optionally Tailscale) and nothing from another app. They start at boot, after the infra, via [`scripts/wsl-startup.sh`](scripts/wsl-startup.sh). Tradecraft is the exception: its containers come back through `restart: unless-stopped` instead ([boot](../../docs/setup/boot.md#not-started-at-boot)).

| Folder | What it is |
|---|---|
| [`portfolio/`](portfolio/README.md) | Public personal site: CMS, blog and resume requests (Go + Next.js, Redis, SQLite) |
| [`tradecraft/`](tradecraft/README.md) | Trading journal with an MCP endpoint for agents (Go + Next.js, Postgres) |
| [`ezbookkeeping/`](ezbookkeeping/README.md) | Expense tracking from receipt photos (third-party image, SQLite) |
| [`scripts/`](scripts/README.md) | Boot, shutdown, backup and restore for this layer, deployed to `~/apps/`. Its backups are separate from the infra layer's. |
| `_template/` | Scaffold for `make new-app` |

To add an app, see [monorepo structure](../../docs/development/monorepo.md#adding-an-app).
