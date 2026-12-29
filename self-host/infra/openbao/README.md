# OpenBao

Open-source secrets manager (the community fork of HashiCorp Vault), which replaced Infisical. **Why we moved:** [ADR 007](../../../docs/adrs/007-openbao-instead-of-infisical.md). See the [system overview](../../../docs/architecture/overview.md).

- **UI and API:** `http://127.0.0.1:8200` on the host, which is also what deploy jobs use. With [Tailscale](../../../docs/architecture/networking.md#without-tailscale) set up, also `https://openbao.<TS_TAILNET>` from your other devices.
- **Storage:** built-in Raft on the `openbao_data` volume. Single node.
- **Unsealing:** automatic, with a static key (`seal "static"`). The key is the GitHub secret `OPENBAO_UNSEAL_KEY`, written to `.env` at deploy, so a reboot or redeploy needs nobody to unseal it.
- **How deploy jobs log in:** with GitHub's own OIDC token (JWT auth, role `deploy`), bound to this repo's `main` branch. No OpenBao credential is stored in GitHub.

## First-time setup (owner only)

Each step is yours, because each one handles a key. Claude never sees them.

1. **Make the unseal key.** On your own machine, run `openssl rand -base64 32`. Save the output in your password manager, then add it as the GitHub repository secret `OPENBAO_UNSEAL_KEY`. **If you lose this key, the data is gone, and so are the backups.**
2. **Deploy.** Run *Deploy Infra - OpenBao* from the Actions tab, or push a change to this folder. It should end with `Initialized false`.
3. **Initialize.** In a host shell, run:
   ```bash
   docker exec -it openbao bao operator init -address=http://127.0.0.1:8200 -recovery-shares=1 -recovery-threshold=1
   ```
   It prints one **recovery key** and the **root token**. Save both in your password manager. The recovery key can't unseal anything; you need it to make a new root token later.
4. **Configure.** Run `bash ~/infra/openbao/setup.sh` and paste the root token when asked. It enables KV v2 at `secret/`, GitHub login and the database feature, and creates the `deploy` and `rotate` logins (see [who can do what](#who-can-do-what)). It's safe to run again.
5. Open the UI and sign in with the root token to check it.

## Changing a secret

In the UI, open `secret/infra`, choose *Create new version*, edit the value and save. Then re-run the deploy of each stack that uses it: containers only read secrets when they start.

## Running a command with the secrets

For a manual run on the host, the same way deploys get their secrets:

```bash
read -rsp "OpenBao token: " BAO_TOKEN; export BAO_TOKEN
cd ~/infra/<stack> && python3 ~/infra/openbao/bao-run.py -- docker compose up -d
```

The token is your root token, or one you create for yourself in the UI. Nothing is printed, but the command you run can print secrets, so don't run `docker compose config` this way.

## Rotation

Secrets get new values on a schedule, so nobody has to remember to change them, and the app is restarted with the new ones. Restarts are fine here ([ADR 007](../../../docs/adrs/007-openbao-instead-of-infisical.md)).

What one rotation run does:

```mermaid
flowchart TD
  A["GitHub starts the stack's deploy<br/>(weekly schedule, or Run workflow with Rotate secrets ticked)"]
  B["The job logs in to OpenBao as rotate<br/>(GitHub's own identity, no stored password)"]
  C["OpenBao changes the Postgres password<br/>(only OpenBao knows it)"]
  D["OpenBao saves new random app secrets<br/>(in secret/infra)"]
  E["The job reads every current value<br/>(same as a normal deploy)"]
  F["The app restarts with them<br/>(its health check proves the database login works)"]
  A --> B --> C --> D --> E --> F
```

Two kinds of secret are rotated:

- **Postgres passwords.** OpenBao's own database feature owns them. It signs in to the database as its own `openbao` user, whose password only OpenBao knows, and changes the app's password when asked. Deploys get it as `<USER>_POSTGRES_PASSWORD`. To see it: `bao read database/static-creds/<user>`, or the database section of the UI.
- **App secrets** (session and signing keys only the stack's own containers use). `bao-run.py --rotate NAME` gives the secret a new random value in `secret/infra`. OpenBao has no feature for this, so it's those few lines.

Never rotated: encryption keys that protect stored data (rotating them makes the data unreadable), and keys that something outside the stack also holds, unless that something is updated in the same run.

### Who can do what

| Login | Who uses it | What it can do |
|---|---|---|
| `deploy` | Every deploy, on a push to `main` | Read secrets and the managed Postgres passwords |
| `rotate` | Only scheduled runs and Run workflow, on `main` | Also change secrets, and bring a database under OpenBao |
| root token | You, in your password manager | Everything, including writing these rules |

[`setup.sh`](setup.sh) writes this table into OpenBao, so it needs the root token. Run it only when the table changes. Rotating, deploying and adding a stack to rotation don't need it.

### Adding a stack with Postgres

1. **Let OpenBao reach the database.** In the stack's `docker-compose.prod.yml` (or its compose file, if it has no separate prod one), put its Postgres service on the `openbao-databases` network, which the OpenBao stack creates:
   ```yaml
   services:
     postgres:
       networks: [default, openbao-databases]
   networks:
     openbao-databases:
       external: true
   ```
2. **Rotate in the deploy.** Give the stack's deploy workflow a `schedule`, a `rotate` checkbox on `workflow_dispatch`, and `--rotate-db USER:CONTAINER:DATABASE` plus one `--rotate NAME` per app secret on its `bao-run.py` line when rotating. Copy them from [`deploy-app-tradecraft.yml`](../../../.github/workflows/deploy-app-tradecraft.yml).
3. **Push, then run the deploy once with Rotate secrets ticked.** The first rotation run brings the database under OpenBao. It creates the `openbao` user, hands it to OpenBao, and OpenBao takes over the app's password. Then it restarts the app. Later runs only rotate.
4. **Delete the stale `<USER>_POSTGRES_PASSWORD`** from `secret/infra`. The managed one wins anyway.

The app's Postgres user has to be a superuser (the official image's `POSTGRES_USER` is), because only a superuser can create `openbao`.

Set up so far: Tradecraft, n8n, Penpot, Hindsight, Portfolio (app secrets only, no database), LiteLLM, Observability (Grafana admin password), Registry, SeaweedFS (admin password; not the S3 keys, which sign 24-hour resume links).

## Moving off Infisical

| Step | Status |
|---|---|
| Stand up OpenBao | Done |
| Copy every secret across and check it matches | Done, 2026-12-22 (48 secrets) |
| Switch every deploy over | Done, 2026-12-22: all 17 workflows ran once from OpenBao and passed |
| Prove rotation works (app secrets and Postgres passwords) | Done 2026-12-22: every stack in the Set up so far list passed a live rotation. Left alone on purpose: MCP_GRAFANA_SERVER_TOKEN (LiteLLM keeps its own copy), PENPOT_SECRET_KEY (encrypts Penpot access tokens), the SeaweedFS S3 keys (sign 24-hour resume links), HINDSIGHT_TENANT_API_KEY, LITELLM_SALT_KEY, EZB_SECRET_KEY (encrypts ezBookkeeping's tokens and two-factor secrets), and keys other services issue |
| Retire Infisical | Done 2026-12-23: stack, workflow and boot/backup entries removed |

**Change secrets in OpenBao only.** New workflows from the [template](../_template/deploy-workflow.yml.template) already use [`bao-run.py`](bao-run.py).

## Backups

The nightly backup tars the `openbao_data` volume along with every other infra volume. **A backup is only usable together with `OPENBAO_UNSEAL_KEY`**, so that key must live off this host, in your password manager.
