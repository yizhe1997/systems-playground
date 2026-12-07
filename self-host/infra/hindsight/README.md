# hindsight

Platform-wide infrastructure service — shared across everything on the host, not scoped to a single showcase project. See [the monorepo guide](../../../docs/MONOREPO_GUIDE.md) for the infra vs apps distinction.

## What this runs

[Hindsight](https://github.com/vectorize-io/hindsight) (MIT) — a self-hosted agent memory service. Any harness (Claude Code on any machine, the DeepSeek harness, future ones) stores and recalls memory through one HTTP API or MCP endpoint, so memory follows the user instead of living on one device. It is infra, not an app, because every agent on the host shares it.

| Service | Image | Role |
|---|---|---|
| `hindsight` | `ghcr.io/vectorize-io/hindsight` (pinned) | API + MCP on `8888`, Control Plane UI on `9999`. Bundles local embedding and reranker models. |
| `db` | `pgvector/pgvector:pg16` | Hindsight's store. Named volume `postgres_data`. |
| `ui-route` | `alpine` | Does nothing but carry the tunnel labels for the Control Plane UI (the sync reads one hostname per container). No network, read-only, no capabilities. |

The language models are not in this stack: they run on a separate GPU machine on the LAN (ports `8001` to `8003`), each behind its own key. They run as systemd services on that machine and start at boot, so they should be up before this service starts. The current build is [Hindsight server build 01](hindsight-server-build-01.md), which differs from [build 00](hindsight-server-build-00.md) only in where Qwen sits on the GPUs. Embeddings run locally inside the image.

## Deploy

Deployed by `.github/workflows/deploy-infra-hindsight.yml` whenever `self-host/infra/hindsight/**` changes on `main`, with secrets from Infisical (`prod`):

- `HINDSIGHT_POSTGRES_PASSWORD`
- `HINDSIGHT_TENANT_API_KEY` — the bearer key clients send. Generate with `openssl rand -hex 32`.
- `HINDSIGHT_LLM_API_KEY` — the key of the main LLM server.
- `HINDSIGHT_CONSOLIDATION_LLM_API_KEY` — the key of the consolidation LLM server.

The model settings are required Infisical values too, with no defaults in the compose file: `HINDSIGHT_LLM_PROVIDER`, `_BASE_URL`, `_MODEL` and `_EXTRA_BODY` for the main LLM, and the same four under `HINDSIGHT_CONSOLIDATION_LLM_` for consolidation. The decision model is optional: it is on when `HINDSIGHT_API_DECISION_MODEL_PROVIDER`, `_BASE_URL`, `_MODEL` and `_API_KEY` are all set, and off when they are not. The values for this setup are in [Hindsight server build 00](hindsight-server-build-00.md#hindsight-settings).

Repository variables: `HOST` (already used by other services). `HINDSIGHT_SUBDOMAIN` is optional (default `memory`).

**Boot.** `wsl-startup.sh` runs a bare `docker compose up -d` here with no secrets. The required values carry `:?` guards, so that run fails closed instead of recreating the container with empty keys, and `restart: unless-stopped` brings the existing containers back. Manual runs on the host need the same environment: use the workflow, or `infisical run -- docker compose up -d`.

**Version bumps are manual.** The image tag is pinned and the service is not watchtower-enabled, because an unattended upgrade can migrate the memory schema. Change the tag in `docker-compose.yml` and redeploy.

## Going public

Nothing is published until `HOST` is set; then `memory.<HOST>` routes to port `8888` via `cloudflared-sync.sh` (label on the container). The only gate on `8888` is the bearer key, so keep it long and rotate it by changing the Infisical value and redeploying. `/metrics` needs no key, so the `cloudflare.tunnel.block-paths=^/+metrics` label makes cloudflared answer 404 for it publicly; on the host it still answers at `http://localhost:8888/metrics`.

### Control Plane UI (`memory-ui.<HOST>`)

The UI (port `9999`) holds the API key, so anyone who reaches it has full access. It always binds to loopback (`http://localhost:9999` on the host, or an SSH tunnel), and is published only when its Cloudflare Access application exists: the `ui-route` service carries the tunnel labels and leaves the hostname empty until `HINDSIGHT_UI_ACCESS_AUD` is set. With the AUD tag and `CF_ACCESS_TEAM` both set, `cloudflared` also rejects any request lacking a valid Access token for this application, so a deleted or mis-scoped policy cannot expose it. A half-set pair leaves it unrouted (see `cloudflared-sync.sh`).

1. **Login method.** Zero Trust → Integrations → Identity providers: *One-time PIN* must be listed (the dsh setup already uses it).
2. **Policy.** Zero Trust → Access controls → Policies. Reuse dsh's *Allow* policy for your own email, or add one the same way (session 24 hours, never a *Bypass*).
3. **Application.** Access controls → Applications → Create new application → Self-hosted and private → Add public hostname. Domain `<HOST>`, subdomain `memory-ui` (or your `HINDSIGHT_UI_SUBDOMAIN`), no path. Attach the policy, enable *One-time PIN*, Create.
4. **HTTPS.** Zone → SSL/TLS → Edge Certificates → *Always Use HTTPS* (zone-wide; already on if dsh is set up).
5. **Copy the Audience (AUD) tag.** Applications → *Configure* on the new application → *Additional settings*. It is an identifier, not a secret.
6. **Publish.** GitHub → Settings → Secrets and variables → Actions → *Variables*: set `HINDSIGHT_UI_ACCESS_AUD` to the tag (`CF_ACCESS_TEAM` is already set for dsh), then run *Deploy Infra - Hindsight*. Within about 30 seconds `cloudflared-sync.sh` adds the route and DNS record.
7. **Verify from outside.** An unauthenticated request must redirect to `cloudflareaccess.com`, never reach the UI:

```bash
curl -sI https://memory-ui.<HOST>/ | grep -i -E "^HTTP|^location"
```

The bearer key on the API hostname is separate: the Access policy does not apply to `memory.<HOST>`, so MCP clients and the hooks are unaffected.

Do not put Cloudflare Access's interactive login in front of it: MCP clients cannot complete the browser flow. If you want a second gate, use an Access *service token* policy and send its two headers from the client.

## Connecting a client

Claude Code (any machine), one bank per project via the URL, or one default bank:

```bash
claude mcp add --transport http hindsight https://memory.<HOST>/mcp/<bank-id>/ \
  --header "Authorization: Bearer <HINDSIGHT_TENANT_API_KEY>"
```

Any other harness: plain HTTP against `https://memory.<HOST>` with the same `Authorization` header (`retain` on the way out, `recall` before a prompt). Interactive API docs are at `/docs`.

## Claude Code memory (automatic)

Claude Code uses Hindsight's own package, [`@vectorize-io/hindsight-coding-agents`](https://hindsight.vectorize.io/sdks/integrations/coding-agents), which adds recall, write-back and `hindsight_*` tools through hooks and an MCP server. It replaces the hook script this repo used to carry. Install on each machine:

```bash
npx @vectorize-io/hindsight-coding-agents install claude-code --server self-hosted --api-url https://memory.<HOST>
```

then edit `~/.hindsight/coding-agent.json` (it holds the bearer key, so it stays out of the repo). The settings used here, chosen to keep extraction cost down and memory shared across harnesses:

```json
{ "apiUrl": "https://memory.<HOST>", "apiToken": "<HINDSIGHT_TENANT_API_KEY>", "bankId": "personal",
  "autoInject": "recall", "retainExtractionMode": "concise", "gitIngest": "none", "autoSeed": false,
  "codebaseSurvey": false, "pageTriggerCron": "17 20 * * *", "autoUpdate": false }
```

`bankId: "personal"` keeps one bank shared with other harnesses (the default is one bank per repo). `autoInject: "recall"` avoids the default low-budget reflect at the first prompt, `codebaseSurvey: false` keeps it from spending Claude tokens, and `autoUpdate: false` pins the version. `pageTriggerCron` is in UTC and overrides the bank's page schedule on the pages the plugin creates, so it matches the bank's (04:17 Singapore time). The plugin retains the whole conversation, not a summary. The installer also registers its own MCP server named `hindsight`, which replaces a direct HTTP entry of that name. Check a machine with the `hindsight_diagnose` tool, or `npx @vectorize-io/hindsight-coding-agents stats`. To pause it on a machine, set `"disabled": true` in the same file.

## Banks

Two banks. The MCP URL decides which one a client writes to (`/mcp/personal/` or `/mcp/<work-bank>/`), so the missions never route anything.

- `personal`: anything that is the owner's own. Any agent may write to it: Claude Code, Hermes, the DeepSeek harness and others.
- `<work-bank>` (its real name is kept out of this repo): the owner's job.

A topic big enough to need its own bank (say, `personal_finance`) can be split out later using the `area:` tags.

Their missions and settings, and why, are in [build 00](hindsight-server-build-00.md#bank-settings).

## Verify

```bash
curl -s -o /dev/null -w "%{http_code}\n" https://memory.<HOST>/health           # 200, liveness is open
curl -s -o /dev/null -w "%{http_code}\n" https://memory.<HOST>/v1/default/banks # 401 without the key
curl -s -o /dev/null -w "%{http_code}\n" -H "Authorization: Bearer <key>" \
  https://memory.<HOST>/v1/default/banks                                        # 200 with it
```

`/health`, `/docs` and `/openapi.json` are reachable without the key (they expose the API shape, not data); everything else, including `/mcp/...`, returns 401. Checked against the pinned image with throwaway keys.

## Not covered yet

- **Backups.** `wsl-backup.sh` snapshots this volume live; it is not on that script's explicit Postgres quiesce list, so a snapshot taken mid-write may not restore cleanly. Add `hindsight` to that list before relying on it.
- **Existing 1.0.0 data.** 1.3.0 was tested on a fresh database only. Starting it on a volume that holds 1.0.0 data migrates the schema in place, which was never tried: start from a fresh volume, or back the old one up first.
