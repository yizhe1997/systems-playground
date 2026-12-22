# OpenBao

Open-source secrets manager (the community fork of HashiCorp Vault), replacing [Infisical](../infisical/README.md). **Why we're moving:** [ADR 007](../../../docs/adrs/007-openbao-instead-of-infisical.md). See the [system overview](../../../docs/architecture/overview.md).

- **UI and API:** `https://openbao.<TS_TAILNET>` (tailnet only), and `http://127.0.0.1:8200` on the host for deploy jobs.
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
4. **Configure.** Run `bash ~/infra/openbao/setup.sh` and paste the root token when asked. It enables KV v2 at `secret/` and GitHub login, and creates the read-only `deploy` policy and role. It's safe to run again.
5. Open the UI on the tailnet and sign in with the root token to check it.

## Changing a secret

In the UI, open `secret/infra`, choose *Create new version*, edit the value and save. Then re-run the deploy of each stack that uses it: containers only read secrets when they start.

## Running a command with the secrets

For a manual run on the host, the same way deploys get their secrets:

```bash
read -rsp "OpenBao token: " BAO_TOKEN; export BAO_TOKEN
cd ~/infra/<stack> && python3 ~/infra/openbao/bao-run.py -- docker compose up -d
```

The token is your root token, or one you create for yourself in the UI. Nothing is printed, but the command you run can print secrets, so don't run `docker compose config` this way.

## Moving off Infisical

| Step | Status |
|---|---|
| Stand up OpenBao | Done |
| Copy every secret across and check it matches | Done, 2026-12-22 (48 secrets) |
| Switch every deploy over | Done, 2026-12-22: all 17 workflows ran once from OpenBao and passed |
| Prove rotation works (app secrets and Postgres passwords) | Not started |
| Retire Infisical | After rotation is proven |

Infisical still runs, but nothing reads from it any more. **Change secrets in OpenBao only.** New workflows from the [template](../_template/deploy-workflow.yml.template) already use [`bao-run.py`](bao-run.py).

## Backups

The nightly backup tars the `openbao_data` volume along with every other infra volume. **A backup is only usable together with `OPENBAO_UNSEAL_KEY`**, so that key must live off this host, in your password manager.
