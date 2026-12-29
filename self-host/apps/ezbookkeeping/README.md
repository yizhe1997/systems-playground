# ezBookkeeping

[ezBookkeeping](https://github.com/mayswind/ezbookkeeping): personal expense tracking, with receipt photos read by a self-hosted model and an MCP endpoint for agents. Third-party image, SQLite, one container.

Owner-only: `http://localhost:18087` on the host, or `https://ezbookkeeping.<TS_TAILNET>` if you use Tailscale ([ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md)). The deploy sets the app's own address to the Tailscale one when `TS_TAILNET` is set.

## Deploy

[`deploy-app-ezbookkeeping.yml`](../../../.github/workflows/deploy-app-ezbookkeeping.yml) runs when the compose files change on `main`. It needs these in OpenBao (`secret/infra`):

| Name | What it is |
|---|---|
| `EZB_SECRET_KEY` | `openssl rand -hex 32`. Never rotate it: it encrypts tokens and stored two-factor secrets. Keep a copy in your password manager, because a restored backup needs it. |
| `EZB_LLM_API_KEY` | A LiteLLM virtual key for `qwen4-receipts` only, MCP blocked, auto-rotation off |

Sign-up is closed. Create your account on the host, once:

```bash
read -rsp "Password: " P; echo
docker exec ezbookkeeping-ezbookkeeping-1 ./ezbookkeeping userdata user-add -n <username> -m <email> -i <nickname> -c MYR -p "$P"; unset P
```

Then sign in, add the default categories (receipt scanning picks from them), and turn on two-factor sign-in.

## Run it locally

```bash
cp .env.example .env     # fill in the values
docker compose up -d     # http://localhost:8087
```

Create your account, set `EZB_ENABLE_REGISTER=false` in `.env`, then run `docker compose up -d` again.

## Receipt photos

The app sends the photo to `EZB_LLM_MODEL` through the [LiteLLM gateway](../../infra/litellm/README.md) and opens a prefilled transaction to confirm. The model server must accept images: for llama.cpp that means it was started with `--mmproj`.

Sharing a photo from the phone's share sheet needs the app installed as a PWA, which needs HTTPS.

## MCP

Endpoint: `/mcp` (POST, bearer token). Create the token in the app's user settings. Tools can read, add and **delete** transactions; a token can be limited to chosen tools.

## Test

Run it against a throwaway copy, because it registers a user:

```bash
EZB_PORT=18087 EZB_ENABLE_REGISTER=true docker compose -p ezb-smoke up -d --wait
node smoke-test.mjs http://127.0.0.1:18087 path/to/receipt.png 23.90
docker compose -p ezb-smoke down -v
```

## Data

Volumes `data` (SQLite) and `storage` (attached pictures). The nightly apps backup stops the app for a moment to copy them ([backups](../../../docs/operations/backups.md)).
