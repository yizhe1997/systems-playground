# n8n

[n8n](https://n8n.io) workflow automation, with Postgres.

| Service | Image | Role |
|---|---|---|
| `n8n` | `systems-playground-n8n` | Built from the pinned `n8nio/n8n` base in [`Dockerfile`](Dockerfile), plus the `youtube-transcript` npm package for Code nodes (`NODE_FUNCTION_ALLOW_EXTERNAL`) |
| `db` | `postgres:14` | n8n's database. External volume `n8n_postgres_data`. |
| `ts-n8n` | `tailscale/tailscale` (pinned) | Serves n8n to the tailnet as the device `n8n` |

- **Address:** `http://localhost:5678` on the host, or `https://n8n.<tailnet>.ts.net` if you use Tailscale. Webhooks use the same name, so outside services can't call them unless n8n is public. Setting the repo variable `N8N_PUBLIC=true` publishes `https://n8n.<HOST>` through the tunnel instead ([networking](../../../docs/architecture/networking.md#optional-public-switches)).
- **`N8N_HOST`** is set by the deploy, not by hand. It is the public name when `N8N_PUBLIC=true`, otherwise the tailnet name if `TS_TAILNET` is set, otherwise localhost, and n8n builds its editor and webhook URLs from it.
- **Secrets** (OpenBao `secret/infra`): `N8N_POSTGRES_PASSWORD`, which OpenBao manages once rotation has run ([rotation](../openbao/README.md#rotation): Saturdays, or Run workflow with *Rotate secrets* ticked). Optional: `N8N_POSTGRES_USER`. Sign-in is n8n's own owner account; the old basic-auth settings were removed in n8n 1.0.
- **Data:** external volumes `n8n_postgres_data` and `n8n_n8n_data`. The nightly backup dumps the database (`n8n:db`) and tars the rest.
- **Updating n8n:** Renovate bumps the `FROM` line in the Dockerfile. Merging rebuilds the image (*Build and Push n8n*) and deploys it.
- **Agents** reach n8n's MCP server through the [LiteLLM hub](../litellm/README.md).

`postgres:14` reached end of life in November 2026. Upgrading it needs a dump and restore, so Renovate holds the major until it is approved on the Dependency Dashboard.

Deploy: *Build and Push n8n* runs when this folder changes, then *Deploy Infra - n8n*.
