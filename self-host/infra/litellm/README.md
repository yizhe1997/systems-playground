# LiteLLM

Shared infra, used across the host. See the [system overview](../../../docs/architecture/overview.md).

One gateway that other stacks call instead of holding tokens themselves. Today it is the **MCP hub**: it holds the tokens for GitHub, PostHog, Grafana, n8n, Hindsight and the rest, and each client gets a [virtual key](https://docs.litellm.ai/docs/proxy/virtual_keys) limited to what it may use. It is also the **model gateway**: since 2026-12-23 Hindsight calls the self-hosted Qwen4 through it. dsh and other agent harnesses, and hosted models (Anthropic, OpenRouter), are not on it yet.

| Service | Image | Role |
|---|---|---|
| `litellm` | `ghcr.io/berriai/litellm` (pinned) | The hub. Admin UI and API on host loopback `127.0.0.1:4010`. |
| `db` | `postgres:16-alpine` | Servers, keys and settings, with the tool tokens encrypted by the salt key. Dumped nightly with the infra backup ([backups](../../../docs/operations/backups.md)). |
| `mcp-grafana` | `grafana/mcp-grafana` (pinned) | Grafana's read-only MCP server, reached only by the hub (see below). |
| `ts-litellm` | `tailscale/tailscale` (pinned) | Serves the UI and API to your tailnet only, at `https://litellm.<tailnet>.ts.net` ([ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md)). |

## How clients reach it

A client stack joins the `litellm-clients` network, which this stack owns, and calls `http://litellm:4000` with its own key. The network is internal (no route out) and holds nothing of this stack but `litellm`, so a client cannot reach the database or `mcp-grafana`. In its compose file a client declares:

```yaml
networks:
  litellm-clients:
    external: true
```

So deploy this stack before any client: dsh's deploy stops with a clear error if the network is missing. Devices on your tailnet (Claude Code, desktop apps) use `https://litellm.<tailnet>.ts.net` instead.

Clients today: [dsh](../dsh/README.md#mcp-tools) (MCP, linked by its deploy).

## Setup

Secrets in OpenBao (`secret/infra`); the deploy fails without any of them:

| Secret | What |
|---|---|
| `LITELLM_MASTER_KEY` | Admin key, `sk-` plus `openssl rand -hex 32`. Also the UI password until you switch that off (below). The deploy replaces it every Sunday 00:00 UTC ([rotation](../openbao/README.md#rotation)), so give every client its own virtual key instead of this one. |
| `LITELLM_SALT_KEY` | `sk-` plus `openssl rand -hex 32`. Encrypts the tokens in the database: **keep a copy**, changing it makes them unreadable. |
| `LITELLM_DB_PASSWORD` | The database password, only until the first rotation: after that OpenBao owns it and changes it weekly, and this copy can be deleted. |
| `GRAFANA_SERVICE_ACCOUNT_TOKEN` | Token of a **Viewer** service account in Grafana. |
| `MCP_GRAFANA_SERVER_TOKEN` | Any random value (`openssl rand -hex 32`) the hub presents to `mcp-grafana`. |
| `TS_AUTHKEY` | First join of the sidecar only ([tailnet setup](../../../docs/architecture/networking.md#tailscale-one-time-setup)). |

Deployed by [`deploy-infra-litellm.yml`](../../../.github/workflows/deploy-infra-litellm.yml) on a push that changes this folder. Optional: `LITELLM_PORT` (host port, default 4010), `GRAFANA_MCP_URL` (default `http://host.docker.internal:3030`).

**Admin UI.** `http://localhost:4010/ui` on the host, or `https://litellm.<tailnet>.ts.net/ui` from your other devices (user `admin`, password is the master key). It is never routed through the Cloudflare tunnel. The sidecar carries the whole hub, so `/mcp` and the API are reachable from your tailnet too, still behind the hub's own keys.

**Sign-in.** Out of the box the UI accepts the shared master key as a password. Once you have created your own admin account (Users, then invite, and set its password through the invitation link), switch that shared login off. It is stored in the database, so it survives restarts, and the master key keeps working as an API key. Run on the host:

```bash
echo '{"general_settings":{"disable_env_credential_login":true}}' > /tmp/disable-env-login.json
# with BAO_TOKEN set: see the OpenBao README
python3 ~/infra/openbao/bao-run.py -- sh -c 'curl -s -X POST http://127.0.0.1:4010/config/update -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H "Content-Type: application/json" -d @/tmp/disable-env-login.json'
```

Check your own account can sign in (private window) first. To undo, send the same request with `false`. Checked on a throwaway stack: the shared login stopped working at once and stayed off after a restart, and the master key still worked as an API key. A fresh database loses the setting, so repeat it after a rebuild.

## Models

Models live in the database (`STORE_MODEL_IN_DB`), added in the UI (*Models → Add Model*) or with `POST /model/new`, so they are not in this repo. Clients call them by name on `/v1/chat/completions` (OpenAI format) or `/v1/messages` (Anthropic format).

| Name | Upstream | Notes |
|---|---|---|
| `qwen4-35b-a3b` | `openai/qwen4-35b-a3b` at `http://<gpu-box>:8001/v1`, the GPU box's llama-server ([Hindsight build 03](../hindsight/docs/hindsight-server-build-03.md)) | 2 slots of 64k context, shared with Hindsight: an agent request takes one of Hindsight's two. The model's entry here may still state the older 32k limit: see [Next](../hindsight/docs/hindsight-server-build-03.md#next) in build 03. The upstream key is the GPU box's `qwen.key`, entered in the UI and stored encrypted in the database. Those two are its only copies, so keep one in your password manager too. Changing it on the GPU box means updating it here. |
| `qwen4-receipts` | the same model and address | LiteLLM Params add `"chat_template_kwargs": {"enable_thinking": false}`: reading a receipt does not need thinking, and it cut scans from 9-24 s to about 8 s. Needs the GPU box's llama-server started with its `mmproj` file. |
| `hs-decide-1-flash` | `hosted_vllm/hs-decide-1-flash` at `http://<gpu-box>:8003`, without `/v1` | Hindsight's decision model ([build 03](../hindsight/docs/hindsight-server-build-03.md)). It takes at most 128 questions per request through the hub. It isn't a chat model: clients call `/v1/systemone`. Set its mode to `Evaluation - /v1/decisions`, so the hub checks it with a decision request instead of a chat one. The upstream key is the GPU box's `decision.key`. |

Checked on 2026-12-22, through the hub:
- `chat_template_kwargs` reaches llama-server unchanged, whether sent at the top level or inside `extra_body`. That's the field Hindsight uses for `reasoning_effort` and `enable_thinking`. Seen with a temporary capture upstream; with `enable_thinking: false` the reply had no reasoning.
- A tool call round trip works: the model called the tool with the right arguments, then answered from its result.

**Clients.** Each one gets its own virtual key, allowed only the models it needs. A key with no MCP servers chosen can use **all** of them, so block MCP on a model-only key explicitly.

| Client | Key allows | Reaches the hub at |
|---|---|---|
| Hindsight | `qwen4-35b-a3b` and `hs-decide-1-flash` only, MCP blocked | `http://litellm:4000/v1`, over `litellm-clients`. For hs-decide, without `/v1` |
| ezBookkeeping | `qwen4-receipts` only, MCP blocked, no auto-rotation (OpenBao holds a copy) | `http://litellm:4000/v1`, over `litellm-clients` |

Checked on 2026-12-23 with Hindsight's key, from inside its container: it sees only `qwen4-35b-a3b`, lists 0 MCP tools ("not allowed to access any MCP servers"), and gets 403 on admin routes. A memory saved and searched through Hindsight showed up in the hub's log as model calls from Hindsight, all 200.

## MCP tools

**Add a tool server** (UI: *MCP Servers → Add New MCP Server*, or the API). Put the token in the server's bearer-token/credentials field, not in *static headers*: the admin API returns static header values in plain text.

```bash
curl -X POST http://127.0.0.1:4010/v1/mcp/server -H "Authorization: Bearer $LITELLM_MASTER_KEY" -H 'Content-Type: application/json'   -d '{"server_name":"github","url":"https://api.githubcopilot.com/mcp/","transport":"http","auth_type":"bearer_token","credentials":{"auth_value":"<fine-grained token>"},"allowed_tools":["search_code","get_file_contents"]}'
```

`allowed_tools` is enforced by the hub, so a tool outside it is hidden and refused even if called directly. Use a fine-grained, least-privilege token as well.

**Tool call time limit.** The hub waits up to 300 seconds for an upstream tool call (`LITELLM_MCP_CLIENT_TIMEOUT` in the compose file; LiteLLM's own default is 60). That is what lets Hindsight's `reflect`, which takes 30 to 65 seconds or more, finish through the hub. A server can override it with its own `timeout` (seconds) through `PUT /v1/mcp/server`, which the UI form does not show. LiteLLM has no upper cap on it, but a call that goes out through the Cloudflare tunnel, as Hindsight's does, is also bound by Cloudflare's default 125 second origin timeout (Cloudflare's docs do not say whether that applies to tunnels, so treat it as likely).

**Grafana through the hub.** The `mcp-grafana` service runs Grafana's official MCP server as a read-only network service (`--disable-write`, which also removes the raw-SQL tools), on the edge network only, so no client can reach it directly. It needs two secrets in OpenBao, and the deploy fails without them: `GRAFANA_SERVICE_ACCOUNT_TOKEN`, a token for a **Viewer** service account (Grafana, Administration, Users and access, Service accounts) so Grafana itself refuses writes, and `MCP_GRAFANA_SERVER_TOKEN`, a random value (`openssl rand -hex 32`) that the hub presents to it. Then register it in the hub: name `grafana_personal`, URL `http://mcp-grafana:8000/mcp`, authentication bearer token set to `MCP_GRAFANA_SERVER_TOKEN`, and limit the tools per key as you do for the others. It reaches Grafana at `http://host.docker.internal:3030` (the observability stack's published port); override with `GRAFANA_MCP_URL`. Checked on a scratch network with fake tokens: 401 without or with a wrong token, 200 with the right one, 62 tools, no write tools, usage reporting to Grafana Labs switched off. Not checked against your real Grafana with a real token.

**OAuth sign-in for tool servers (Atlassian, Slack).** These sign in through a browser, and the hub rejects the redirect unless it knows its own origin: Tailscale Serve ends TLS, so inside the container the hub only sees http. The compose file therefore sets `PROXY_BASE_URL` to `https://litellm.<TS_TAILNET>` when `TS_TAILNET` is set. Always open the hub from that address when you click Connect. The redirect happens in your browser, which is on the tailnet, so the provider never has to reach the hub. Not yet checked with a real Atlassian sign-in on the Tailscale name.

Known gaps: the database (`litellm_db_data`) is not backed up, same as `dsh_home`; the hub uses about 650 MB of memory; LiteLLM is pinned and updates are manual.

**Checked on a throwaway stack with fake secrets** (not on the live host): a client reaches `litellm` but not its database or the internet; a client key can use tools but gets 401/403 on adding servers, minting or listing keys; its server listing shows only the servers it was granted and no token values; a caller-supplied `x-mcp-<server>-authorization` header **replaces** the configured upstream token for that call, so rely on `allowed_tools`, per-key permissions and a scoped token, never on a header the hub injects.

## Known gaps

- The hub uses about 650 MB of memory.
- LiteLLM is pinned and held for review by Renovate (`stateful` label), since an update can migrate its database.
