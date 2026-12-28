# hindsight

Shared infra: every agent on the host uses it. See the [system overview](../../../docs/architecture/overview.md).

## What this runs

[Hindsight](https://github.com/vectorize-io/hindsight) (MIT) — a self-hosted agent memory service. Any harness (Claude Code on any machine, the DeepSeek harness, future ones) stores and recalls memory through one HTTP API or MCP endpoint, so memory follows the user instead of living on one device. It is infra, not an app, because every agent on the host shares it.

| Service | Image | Role |
|---|---|---|
| `hindsight` | `ghcr.io/vectorize-io/hindsight` (pinned) | API + MCP on `8888`, Control Plane UI on `9999`. Bundles local embedding and reranker models. |
| `db` | `pgvector/pgvector:pg16` | Hindsight's store. Named volume `postgres_data`. |
| `ts-memory-ui` | `tailscale/tailscale` (pinned) | Serves the Control Plane UI over HTTPS to your tailnet only, as the device `memory-ui` (ADR 005). Userspace networking, no capabilities. |

The language models are not in this stack: they run on a separate GPU machine on the LAN, as systemd services that start at boot, so they should be up before this service starts. Hindsight doesn't call them directly: its model calls go through the [LiteLLM hub](../litellm/README.md#models) at `http://litellm:4000/v1`, over the `litellm-clients` network, with a key that can use only `qwen4-35b-a3b` and `hs-decide-1-flash`. So LiteLLM has to be up too, and its stack deployed before this one. The current build is [Hindsight server build 03](docs/hindsight-server-build-03.md): one model, split over two GPUs, serves the main and the consolidation calls, and the decision model on a third GPU also ranks search results. Earlier builds: [00](docs/hindsight-server-build-00.md), [01](docs/hindsight-server-build-01.md), [02](docs/hindsight-server-build-02.md). Embeddings run locally inside the image.

## Deploy

Deployed by `.github/workflows/deploy-infra-hindsight.yml` whenever `self-host/infra/hindsight/**` changes on `main`, with secrets from OpenBao (`secret/infra`):

- `HINDSIGHT_POSTGRES_PASSWORD`, only until the first rotation: after that OpenBao owns it and changes it every Saturday 22:00 UTC, or on demand (Run workflow, tick *Rotate secrets*; [rotation](../openbao/README.md#rotation))
- `HINDSIGHT_TENANT_API_KEY` — the bearer key clients send. Generate with `openssl rand -hex 32`.
- `HINDSIGHT_LLM_API_KEY` — Hindsight's LiteLLM virtual key (models: `qwen4-35b-a3b` and `hs-decide-1-flash`; MCP blocked).
- `HINDSIGHT_CONSOLIDATION_LLM_API_KEY` — the same key.

The model settings are required OpenBao values too, with no defaults in the compose file: `HINDSIGHT_LLM_PROVIDER`, `_BASE_URL`, `_MODEL` and `_EXTRA_BODY` for the main LLM, and the same four under `HINDSIGHT_CONSOLIDATION_LLM_` for consolidation. The decision model is optional: it is on when `HINDSIGHT_API_DECISION_MODEL_PROVIDER`, `_BASE_URL`, `_MODEL` and `_API_KEY` are all set, and off when they are not. The main LLM's values are in [build 02](docs/hindsight-server-build-02.md), and the decision model's in [build 03](docs/hindsight-server-build-03.md#switching-hindsight-over).

Repository variables: `HOST` (already used by other services). `HINDSIGHT_SUBDOMAIN` is optional (default `memory`).

**Boot.** `wsl-startup.sh` runs a bare `docker compose up -d` here with no secrets. The required values carry `:?` guards, so that run fails closed instead of recreating the container with empty keys, and `restart: unless-stopped` brings the existing containers back. Manual runs on the host need the same environment: use the workflow.

**Version bumps are manual.** The image tag is pinned because an unattended upgrade can migrate the memory schema. Renovate opens a PR for a new version (labelled `stateful`, never auto-merged); review it, merge, and the deploy runs.

## Going public

Nothing is published until `HOST` is set; then `memory.<HOST>` routes to port `8888` via `cloudflared-sync.sh` (label on the container). The only gate on `8888` is the bearer key, so keep it long and rotate it by changing the OpenBao value and redeploying. `/metrics` needs no key, so the `cloudflare.tunnel.block-paths=^/+metrics` label makes cloudflared answer 404 for it publicly; on the host it still answers at `http://localhost:8888/metrics`.

### Control Plane UI (`memory-ui.<tailnet>.ts.net`)

The UI (port `9999`) holds the API key, so anyone who reaches it has full access. It is never on the public internet: on the host it is at `http://localhost:9999`, and from your other devices at `https://memory-ui.<tailnet>.ts.net`, served only to your tailnet by the `ts-memory-ui` sidecar ([ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md)).

Setup is the one-time Tailscale setup in the [dsh README](../dsh/README.md#reaching-it-from-your-devices-tailscale) (account, MagicDNS and HTTPS, the `tag:selfhost` policy, `TS_AUTHKEY` in OpenBao). Hindsight needs nothing more: the next *Deploy Infra - Hindsight* run starts the sidecar, which joins as `memory-ui`. That deploy also removes the old `ui-route` container (`--remove-orphans`). Not yet checked against a real tailnet that the UI works behind Tailscale Serve.

The bearer key on the API hostname is separate: `memory.<HOST>` stays on the Cloudflare tunnel, so MCP clients and the hooks are unaffected.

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

Their missions and settings, and why, are in [build 00](docs/hindsight-server-build-00.md#bank-settings).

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
