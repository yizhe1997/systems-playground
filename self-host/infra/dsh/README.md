# DeepSeek Harness (dsh)

Self-hosted AI agent harness ([deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness), developer preview) that runs model-generated commands. It is treated as untrusted: pinned npm release, isolated network, keys it cannot read. The reasoning and what was verified are in [ADR 004](../../../docs/adrs/004-dsh-isolation-and-access.md).

## Architecture

![dsh stack: trust zones, key custody and isolation](../../../docs/diagrams/dsh-stack-trust-zones.png)

Interactive version: [`dsh-stack-trust-zones.html`](../../../docs/diagrams/dsh-stack-trust-zones.html).

| Service | Image | Role |
|---|---|---|
| `dsh` | `systems-playground-dsh` | The harness. Holds only placeholder keys. Non-root, read-only rootfs, no capabilities. Attached only to the internal `sandbox` network, and to `litellm-clients` to reach the [LiteLLM hub](../litellm/README.md) (see [MCP tools](#mcp-tools)). |
| `gateway` | `systems-playground-dsh-gateway` | nginx. The sole published port (`127.0.0.1:3080`). Relays the UI to `dsh`, and is dsh's LLM endpoint: it injects the real OpenRouter/Anthropic key, verifies the upstream certificate, and forwards only the chat and models endpoints. |
| `egress` | `systems-playground-dsh-egress` | squid. The agent's only route to the public internet (ports 80/443, for web, git and npm). Refuses loopback, RFC 1918, link-local and CGNAT destinations: the host, the LAN, every other stack's published ports. |
| `ts-dsh` | `tailscale/tailscale` (pinned) | Tailscale sidecar: serves dsh over HTTPS to your tailnet only (see [Reaching it from your devices](#reaching-it-from-your-devices-tailscale)). Userspace networking, no capabilities, on `edge` only. |

**Why the split.** A process running as the same user can read another's environment from `/proc`, so any key placed in `dsh` is readable by the agent, even though dsh scrubs credential-named variables for the commands it spawns. Keys therefore live only in the gateway. And a normal container can reach every service published on the host, so `dsh` sits on a network with no route out at all. Model-authored scripts that ignore the proxy variables simply have no route.

## Run locally

```bash
cp .env.example .env        # add OPENROUTER_API_KEY and/or ANTHROPIC_API_KEY
# start ../litellm first: dsh joins its litellm-clients network
docker compose up -d --build
sh link.sh                  # launch URL
```

Open the launch URL once per browser; it is exchanged for a 30-day session cookie. `settings.seed.yaml` registers OpenRouter (`deepseek/deepseek-v4.1-flash-1017`) and Anthropic (`claude-sonnet-5`, `claude-haiku-4-5-20251001`) against the gateway. It is copied only into an empty `dsh_home` volume; on an existing volume change providers in Settings → Models.

## Deploy

`build-infra-dsh.yml` builds the three images into the self-hosted registry; `deploy-infra-dsh.yml` then pulls them to `$INFRA_BASE_DIR/dsh` with secrets from Infisical (`prod`): `OPENROUTER_API_KEY` and/or `ANTHROPIC_API_KEY`, plus the shared `REGISTRY_*` ones. Use dedicated keys with spend limits.

- **Boot.** The workflow installs the file as `compose.yml`, not `docker-compose.yml`, on purpose: `wsl-startup.sh` runs a bare `docker compose up -d` on every `*/docker-compose.yml`, which would recreate the gateway with blank keys. Under this name the boot script skips it and `restart: unless-stopped` restores the existing containers. `docker compose stop` is the kill switch and survives a reboot.
- **Manual runs on the host** need the same environment. Use the workflow (or `python3 ~/infra/openbao/bao-run.py -- docker compose up -d` [with `BAO_TOKEN` set](../openbao/README.md#running-a-command-with-the-secrets)); a bare `docker compose up -d` there blanks the keys.
- **Backups.** `wsl-backup.sh` discovers services by that same glob, so `dsh_home` (settings, session history) is not backed up.

## Reaching it from your devices (Tailscale)

dsh is never on the public internet. Its Tailscale sidecar (`ts-dsh`) joins your tailnet as its own device and serves HTTPS only to devices signed in to your tailnet, at `https://dsh.<tailnet>.ts.net`. The reasoning is in [ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md). Until `TS_TAILNET` is set, it stays on the host loopback only.

Setup: do the [one-time tailnet setup](../../../docs/architecture/networking.md#tailscale-one-time-setup) (account, MagicDNS and HTTPS, the `tag:selfhost` policy, `TS_AUTHKEY`, `TS_TAILNET`), then run *Deploy Infra - dsh*. The device `dsh` appears in the Tailscale admin console. To check: from a tailnet device, `curl -s -o /dev/null -w "%{http_code}\n" https://dsh.<tailnet>.ts.net/` gives `401` (dsh's own cookie gate). From a device that is not on the tailnet, the name doesn't resolve at all.

dsh trusts the Host `dsh.<TS_TAILNET>` (`DSH_TRUSTED_HOSTS`) and binds its cookie to it, so open dsh by that name. Serve passes the browser's Host through, which `/api` answering `401` rather than `403` confirms.

## Getting a launch link

dsh generates a new launch URL every time it starts (it is reusable until the next restart, not single-use), and you need one only for a new browser (or after the 30-day cookie expires). Two ways to get it:

- **On the host or from Windows:**

```bash
wsl -e bash -c "cd ~/infra/dsh && sh link.sh"
```

  It prints the Tailscale `https://dsh.<tailnet>.ts.net` link when `TS_TAILNET` is set, otherwise the loopback one. `sh link.sh local` forces the loopback link.
- **From anywhere (GitHub or Discord):** run the *dsh - Send Launch Link* workflow (Actions → Run workflow, from the website or mobile app). The link is posted to a private Discord channel and masked in the public run log. When `TS_TAILNET` is set the message carries two links with the same token: the Tailscale one for any device on your tailnet, and a loopback one (`http://127.0.0.1:…`) that only works in a browser on the host machine, as the fallback for model and settings editing. It needs a Discord webhook URL stored in Infisical as `DSH_LINK_WEBHOOK_URL`.

Either way the link is a credential. It is useless on a device that is not on your tailnet, and it stops working when dsh next restarts (until then it can be reused), so keep the Discord channel private.

## MCP tools

dsh's own MCP client is installed but ships with no servers. Rather than putting tokens inside dsh (the agent can read anything in its own container, see ADR 004), the [LiteLLM hub](../litellm/README.md) holds them. dsh reaches it over the `litellm-clients` network and gets a single entry pointing at `http://litellm:4000/mcp/` with a **virtual key that can only call MCP tools**. Adding GitHub, PostHog or anything else later is done in the hub, with no change to this repo. The hub is its own stack, so deploy it before dsh.

**Link dsh.** The deploy does this for you. Once dsh is up it runs `mcp-link.sh --restart` as a best-effort step: if dsh already holds a working hub key it changes nothing; otherwise it creates a key limited to MCP tools with tool search on. That key is granted no server of its own: dsh can use a server only if it is flagged "available to all keys" in the hub (a toggle on the server's form), or if you named it when running the script by hand. A server that is neither is invisible to dsh, writes dsh's MCP entry, revokes the old key and restarts dsh. A failure only prints a warning and never blocks the deploy: typical causes are that dsh has never started (run the deploy again), or that its MCP file holds hand-written entries, which the script refuses to overwrite.

Run it by hand to rotate the key, or to grant it named servers instead of relying on the "available to all keys" flag (this also replaces the current key):

```bash
# with BAO_TOKEN set: see the OpenBao README
cd ~/infra/dsh && python3 ~/infra/openbao/bao-run.py -- sh mcp-link.sh --rotate --restart github posthog
```

The key has tool search switched on, so dsh sees four small tools (`mcp_tool_search`, `mcp_tool_call`, and two for agents and skills) instead of every server's full tool list; the model searches, then calls what it found.

dsh's own MCP client has a 60 second limit per tool call (`toolCallTimeoutMs`), separate from the hub's 300.

## Auth model (checked against 0.1.5-rc.2)

- Every `/api` call needs a signed `HttpOnly; SameSite=Strict` cookie, minted by exchanging the launch token. The token rotates on every start and is accepted only at `GET /?token=`, not on API paths and not as a bearer.
- The cookie is bound to the hostname it was minted for and has no `Secure` flag. It is a bearer for 30 days: anyone holding it has a shell in the container.
- `/api` enforces a Host/Origin fence: loopback or `DSH_TRUSTED_HOSTS` (`dsh.<TS_TAILNET>`) only; anything else gets 403.
- dsh refuses `--host 0.0.0.0`; `entrypoint.sh` forwards its port and the gateway is the only thing published.
- Revoke every session by deleting the `client-connection/browser-session` record in `.credentials.yaml` (in the `dsh_home` volume) and restarting.

## Editing models and settings from a public hostname

Upstream dsh enables host settings (Settings → Models, the provider directory, General) only when the page's own hostname is loopback. On a non-loopback hostname such as `dsh.<tailnet>.ts.net` it shows *Loading the provider directory failed: settings are unavailable in this browser*, and models cannot be created or edited. The restriction is in the browser client only; the server has no such check.

Since 0.3.0, upstream dropped that check for Settings → Models and the provider directory; only the General page still has it. The image therefore patches that one client-side check at build time (`patch-remote-settings.js`, run from the `Dockerfile`). Checked against a non-loopback hostname: the unpatched image reproduces the error, the patched one loads Settings → Models with the seeded providers, and a settings change made from that page is written to `settings.yaml`. Every request still has to come from your tailnet, pass the trusted-host fence and dsh's session cookie, and the agent can already edit `settings.yaml` itself (same user, writable volume), so this removes no protection.

- **On a dsh upgrade** the patch fails the image build unless each expected line is present exactly once. Then review the new upstream code and update the script, or drop the patch if upstream has lifted the restriction.
- **Fallback if it ever stops working:** the loopback link. `sh link.sh local` prints it (from Windows: `wsl -e bash -c "cd ~/infra/dsh && sh link.sh local"`), and the *dsh - Send Launch Link* workflow includes it in the Discord message. Open it in a browser on the host machine. Settings are stored in the `dsh_home` volume, so they apply to every browser.

## Workspaces and uploads

The workspace picker browses the **server's** filesystem, so folders on your own device are not visible to it. Whatever the agent may touch is bind-mounted from `DSH_WORKSPACES_DIR` (default `./workspaces`, on the host `~/infra/dsh/workspaces`) at `/workspace`. Put or clone the repos you want worked on there; on the WSL host that folder is also reachable from Windows at `\\wsl.localhost\Ubuntu\home\yizhe\infra\dsh\workspaces`. Get changes back to your dev checkout with git.

The container's root filesystem is read-only, so the only writable places are `/workspace`, the `dsh_home` volume and `/tmp`. `HOME` is set to `/workspace`, so the picker starts there and `git`/`npm` keep their dotfiles and caches in that folder (`.gitconfig`, `.npm`, ...). Creating a folder anywhere else, for example under `/home/node`, fails with `EROFS: read-only file system`.

Files you attach in a chat are uploaded by the browser and stored on the server under `$DSH_HOME/attachments` (in the `dsh_home` volume), so they work from any device. Images need a model that declares image input; hand-declared models in `settings.seed.yaml` do so explicitly.

## Residual risk

- The agent can still spend whatever credit the keys carry, and read or write everything under `/workspace`. Key limits are the cap.
- `egress` allows the public internet, so workspace content could be sent anywhere. Turning it into an allowlist is one `squid.conf` change.
- Developer-preview software with compatibility-breaking releases; the version is pinned in the `Dockerfile`.
