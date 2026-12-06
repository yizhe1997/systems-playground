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

Nothing is published until `HOST` is set; then `memory.<HOST>` routes to port `8888` via `cloudflared-sync.sh` (label on the container). The only gate on `8888` is the bearer key, so keep it long and rotate it by changing the Infisical value and redeploying.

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
  "codebaseSurvey": false, "pageTriggerCron": "0 4 * * *", "autoUpdate": false }
```

`bankId: "personal"` keeps one bank shared with other harnesses (the default is one bank per repo). `autoInject: "recall"` avoids the default low-budget reflect at the first prompt, `codebaseSurvey: false` keeps it from spending Claude tokens, and `autoUpdate: false` pins the version. The installer also registers its own MCP server named `hindsight`, which replaces a direct HTTP entry of that name. Check a machine with the `hindsight_diagnose` tool, or `npx @vectorize-io/hindsight-coding-agents stats`. Verified on one machine only: recall injected at prompt time, and the whole conversation retained (a completed retain, 93 facts) at a size of about 280k characters, far larger than the old condensed transcript, so watch the extraction key's spend.

## Banks

Two banks, a personal one and a work one, applied on 2026-12-06 with `PATCH /v1/default/banks/{id}/config` (body `{"updates": {...}}`). The MCP URL decides the bank, so the missions never route anything: `/mcp/personal/` and `/mcp/<work-bank>/`.

- `personal`: anything that is the owner's own. Any agent may write to it: Claude Code, Hermes, the DeepSeek harness and others.
- `<work-bank>` (its real name is kept out of this repo): the owner's job.

A topic big enough to need its own bank (say, `personal_finance`) can be split out later using the `area:` tags, so nothing needs it now.

### Missions

`retain_mission`, `personal`:

> This bank is the owner's own long-term memory, written to by any AI agent they use. Keep what will matter later: decisions and the reasons for them, preferences and ways of working, how their projects, servers and tools are set up, problems and how they were fixed, plans, and where each piece of work stands.
>
> Keep identifiers verbatim, because they are how this bank is searched: commit hashes, ticket and log IDs, URLs, file paths, exact commands, config keys, version numbers and dates. One claim per fact.
>
> Mark how sure each fact is: decided by the owner or only suggested by an agent; done, committed, deployed or verified, or only planned. Never turn a suggestion or a plan into a decision, and never assume the owner agreed. When a later decision replaces an earlier one, record the new one and what it replaced.
>
> For a problem that was solved, keep what triggered it, the symptom, the cause if known, what did not work, the fix, and how it was checked. Scope it to the project, machine, tool or version; do not turn a local quirk into a general rule.
>
> Never store personal data or secrets as values: no passwords, API keys, tokens, account or card numbers, ID numbers, email addresses, phone numbers, home addresses, health or money details. Never store facts about other people (colleagues, clients, candidates, family); mention them only by role when a decision needs it. When such a thing matters, store only a reference to where it lives (a file path, URL, ticket or log ID, or the name of the secret in the secret manager), never the value itself. Never store pasted code, logs or command output: store the conclusion and a pointer to the source (commit, file, log ID).

`retain_mission`, `<work-bank>`: the same, except for two parts. Its first paragraph reads "This bank is the owner's memory of their job at <employer>, written to by any AI agent they use for that work. Keep what will matter later: how their work systems, projects and processes are set up, decisions and the reasons for them, conventions, problems and how they were fixed, their tasks and where each stands." Before the last paragraph it adds "Never store company-confidential content itself (customer or candidate records, contracts, prices, internal figures): store a reference to it."

`reflect_mission`, `personal`: "You are the owner's long-term personal memory, answering the owner or one of their agents. Ground every answer in stored memories; when one decision replaced another, give the newest and say it replaced the old one. Say plainly when memory does not know or when memories conflict. Give references (IDs, URLs, file paths) instead of reconstructing personal data or secrets." The `<work-bank>` mission is the same, but it opens with "You are the owner's work memory for their job at <employer>" and its references are "ticket IDs, URLs, document links".

Why the missions read this way:

- **References, not values.** There is always a way to point to sensitive data (an ID, a URL, a secret's name), so the value itself never needs to be stored.
- **Decided versus only suggested.** Many agents write to these banks. Without this, one agent's idea comes back later as the owner's decision.
- **No "work does not belong here" line in `personal`.** The URL already routes work to `<work-bank>`. That line could only make the extractor drop things that are the owner's own.

### Settings

| Setting | Value | Why |
|---|---|---|
| `disposition_skepticism` / `_literalism` / `_empathy` | 4 / 4 / 2 | Agents sometimes store guesses, so reflect leans towards checked facts and exact decided values. These only affect reflect. |
| `retain_extraction_mode` | `concise` | Fewest facts, so the least Qwen time. |
| `retain_custom_instructions` | unset | It only works in `custom` mode, which replaces the built-in extraction rules. |
| `retain_chunk_size` | `6000` (default `3000`) | Half as many Qwen calls on a long transcript. Each call also carries a fixed extraction prompt of a few thousand tokens. |
| `retain_strategies` / `retain_default_strategy` | `{"general": {"retain_extraction_mode": "concise"}}` / `general` | The coding-agents plugin sets a default strategy only when the bank lacks one. Without this, the plugin's `git` strategy, with its commit-message mission, would become the default for every writer, including non-Claude agents. |
| `entity_labels` | `personal`: an `area` group (`multi-values`, `tag: true`) with the values coding, self-hosting, ai-tools, trading, finance, health, learning and life-admin. `<work-bank>`: none yet. | Lets recall filter by area, and lets a bank be split by tag later. |
| `observations_mission` | unset | Setting it replaces the built-in consolidation rules completely. |
| `enable_observations` / `enable_auto_consolidation` | on / on | They run on Gemma, which is fast. Pages are built from observations. |
| `page_default_trigger` | `{"refresh_after_consolidation": false, "refresh_cron": "17 20 * * *"}`; for `<work-bank>`, `"47 20 * * *"` | Pages refresh once a day at 04:17 and 04:47 Singapore time, not after every consolidation. See below. |
| `mental_model_min_refresh_interval_seconds` | `21600` (default `0`) | A burst of automatic triggers folds into one refresh every 6 hours at most. |
| `memory_defense` | `{"enabled": true, "default_action": "allow", "rules": [{"on": "sensitive_data", "action": "redact"}]}` | 45 regexes, no LLM cost. Any secret or ID that slips past the mission is stored as `[REDACTED:type]`. |
| `default_timezone` | `Asia/Singapore` | Memory dates are written in local time. |
| `mission`, `background`, `disposition` on the bank | empty | Deprecated in 1.3.0. `reflect_mission` and the `disposition_*` config fields replace them. |

**Why pages refresh once a day.** On 2026-12-06 the old `personal` bank's page refreshes looped. Each one ran reflect on Qwen, hit `HINDSIGHT_API_REFLECT_WALL_TIMEOUT` (300 s, which also bounds a refresh) and was retried, and Qwen did nothing else in the meantime. A failed refresh is retried, then the page's automatic triggers pause until a refresh succeeds. The minimum interval counts from the last *successful* refresh, so it does not slow the retries. What helps is refreshing less often, which the daily cron does, and refreshes that finish in time.

Two further fixes have not been applied:

- **Run refreshes on Gemma.** `HINDSIGHT_API_MENTAL_MODEL_REFRESH_LLM_*` (server env, falls back to `REFLECT_LLM_*`) can move refreshes off Qwen. Gemma's 16k context may be too small for a large page.
- **Change the plugin's page schedule.** The plugin's `pageTriggerCron` (`0 4 * * *` UTC) overrides the bank default on the pages the plugin creates.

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
