# Penpot

Shared infra, used across the host. See the [system overview](../../../docs/architecture/overview.md).

## What this runs

Self-hosted [Penpot](https://penpot.app) — an open-source Figma alternative. Adopted specifically so wireframe/design work for `self-host/apps/tradecraft/` isn't blocked by Figma's Starter-plan MCP rate limit (10 tool calls/minute, applies even to a Full seat — the seat tier doesn't override the team's plan tier). It's platform-wide infra, not app-scoped, because any future project's design work can use the same instance.

Full stack (`docker-compose.yml`, adapted from Penpot's official compose file, fetched 2026-09-24): frontend, backend, admin console, exporter, MCP component, Postgres 15, Valkey (websockets/cache), and a temporary Mailpit SMTP sink for registration emails.

## Setup

1. Copy `.env.example` to `.env`, fill in `PENPOT_SECRET_KEY` (generate per the comment in the file) and `PENPOT_POSTGRES_PASSWORD`.
2. First-time only: register an account through the Penpot UI once it's up — there's no separate admin bootstrap step.

**Where it is reachable.** Not on the public internet by default. The `ts-penpot` sidecar serves it to your tailnet devices at `https://penpot.<tailnet>.ts.net`, and the deploy sets `PENPOT_PUBLIC_URI` to that name from the `TS_TAILNET` repo variable (Penpot only works from the origin in `PENPOT_PUBLIC_URI`). On the host itself it is `http://localhost:9001`. MCP clients use `https://penpot.<tailnet>.ts.net/mcp/stream?userToken=...`, so they must run on a tailnet device. To publish it instead at `https://penpot.<HOST>` through the Cloudflare tunnel, set the repo variable `PENPOT_PUBLIC=true` and redeploy: that becomes `PENPOT_PUBLIC_URI`, so the tailnet name then stops working and MCP clients move to the public name. See [ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md).
3. **MCP for AI-driven design (e.g. Claude Code)**: the `penpot-mcp` container above is Penpot's bundled component and is network-internal only — it is not directly usable by an external MCP client out of the box. The actual client-facing piece is a separate package (`@penpot/mcp`, run via `npx @penpot/mcp` or built from `penpot/mcp` in the Penpot repo) that exposes a Streamable HTTP endpoint (default `http://localhost:4401/mcp`) and bridges to a **live browser tab**: you open Penpot in a browser, load the Penpot MCP plugin inside it, and click "Connect to MCP server" — that tab must stay open and active for the session (browsers suspending inactive tabs breaks the connection). This is architecturally different from Figma's server-side API and is set up separately from this deploy. See `penpot/penpot`'s `mcp/README.md` for the full client-connection steps.

## Deploy

Deployed automatically by `.github/workflows/deploy-infra-penpot.yml` whenever `self-host/infra/penpot/**` changes on `main`. Also started on host boot: `self-host/infra/scripts/wsl-startup.sh` auto-discovers any `self-host/infra/*/docker-compose.yml`, so no separate registration step is needed there.

**Rotation.** The same workflow rotates the Postgres password every Saturday 21:00 UTC, and on demand (Run workflow, tick *Rotate secrets*); OpenBao owns it after the first run, so `PENPOT_POSTGRES_PASSWORD` in `secret/infra` is only used before that ([rotation](../openbao/README.md#rotation)). `PENPOT_SECRET_KEY` is never rotated: Penpot encrypts every access token (the MCP one too) with a key derived from it.
