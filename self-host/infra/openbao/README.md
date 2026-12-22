# OpenBao

Open-source secrets manager (the community fork of HashiCorp Vault), replacing [Infisical](../infisical/README.md). Infisical keeps running until every deploy has moved over. See the [system overview](../../../docs/architecture/overview.md).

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

## Migration from Infisical

Infisical stays live and authoritative until step 4. Every step can be undone by switching a workflow back.

1. **Stand up OpenBao.** This stack, plus the first-time setup above.
2. **Copy the secrets.** Re-run `bash ~/infra/openbao/setup.sh`, which creates the write role `migrate`. Then run *Migrate Secrets to OpenBao* from the Actions tab. It reads everything deploys see today (Infisical `prod`, path `/`) and writes it to `secret/infra`. It reads the copy back and fails if any key or value differs, printing key names only. Then it deletes the `migrate` role. Values go from one service straight into the other, and nobody sees them. Infisical's own bootstrap secrets stay in GitHub, same as now. To sync again before the cutover, re-run setup.sh and then the workflow; each run saves a new KV version.
3. **Switch deploys one stack at a time.** A shared step logs in with OIDC, reads `secret/infra` and exports it as environment variables, replacing the four Infisical CLI steps each workflow has today. Start with a low-risk stack (Uptime Kuma), check it, then do the rest. Each switch is its own small commit, so rolling back is a revert.
4. **Retire Infisical.** Wait until every deploy has run green from OpenBao for a week. Then take a final backup, remove the stack and its workflow, and delete the `INFISICAL_*` GitHub secrets and variables.

## Rotation (after migration)

- **Database passwords:** OpenBao's database engine (static roles) changes the Postgres password on a schedule. A redeploy then hands the new value to the app, because containers only read secrets at start.
- **Random app tokens** (NextAuth secrets, service tokens, the LiteLLM master key): OpenBao has nothing that rotates an arbitrary value. They need a small scheduled job (generate, write, redeploy), or rotation by hand.
- **Encryption keys** (`LITELLM_SALT_KEY`, `PENPOT_SECRET_KEY`, this stack's unseal key) are never rotated this way. Changing them makes stored data unreadable.

## Backups

The nightly backup tars the `openbao_data` volume along with every other infra volume. **A backup is only usable together with `OPENBAO_UNSEAL_KEY`**, so that key must live off this host, in your password manager.
