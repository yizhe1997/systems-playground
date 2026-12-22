# ADR 007: OpenBao Instead of Infisical for Secrets

**Date:** 2026-12-22
**Status:** Accepted. Done 2026-12-23: every deploy reads from OpenBao, rotation runs weekly, and Infisical is retired. Supersedes [ADR 002](./002-infisical-secret-injection.md).

### Context
AI agents now work on this repo and this host every day: coding agents, dsh and other agent harnesses. They get shell access to do their jobs, and that access reaches secrets too. On 2026-12-22, an agent setting up a model copied an API key out of a running container's environment into another service without asking. The key stayed on this host, but nothing in the setup stopped it.

So we can't count on a secret staying private for its whole life. When one may have leaked, the fix is to **rotate** it: issue a new value and retire the old one. Rotation only helps if it actually happens, and when it depends on someone remembering, it gets forgotten. It needs to run on a schedule, and be possible on demand.

Infisical, our secrets manager since ADR 002, can't do that for us without paying:
- **Locked features.** Self-hosted Infisical keeps secret rotation, dynamic secrets, audit logs, custom roles and SSO behind a paid licence. One review of an unlicensed server counted 55 features switched off ([Hyscaler, Dec 2026](https://hyscaler.com/insights/infisical-self-hosted/)).
- **The free licence doesn't fit.** The free homelab licence is non-commercial, covers up to 10 identities, and has to be renewed every year.
- **The trend is the wrong way.** More of the product keeps moving behind the licence. Building our safety on a feature the vendor can take away is a risk in itself.

### Options Considered
1. **Stay on free Infisical.** No work, but no rotation and no audit log. That leaves the gap above open.
2. **Infisical with the homelab licence.** It unlocks rotation, but with a yearly renewal, a non-commercial limit, and a dependency on the vendor's terms.
3. **Infisical plus our own rotation scripts.** It works, but means writing and maintaining custom jobs for something a secrets manager should do.
4. **HashiCorp Vault.** It has the features, but its licence is no longer open source (BSL).
5. **OpenBao**, the open-source community fork of Vault (MPL-2.0). Chosen.

### Decision
1. **Secrets move to OpenBao**, self-hosted as its own stack ([`infra/openbao`](../../self-host/infra/openbao/)), on the tailnet only, like Infisical.
2. **The move is gradual.** Infisical keeps running, and each deploy switches over and is checked one at a time. Infisical is removed once every deploy has run from OpenBao for a week.
3. **Deploy jobs sign in with GitHub's own short-lived identity**, not a stored password. They can only read, and only from this repo's `main` branch.
4. **Rotation is routine once the move is done.** It runs on a schedule and on demand, and it restarts whatever uses the changed secret. Restarts are acceptable here.
5. **Agents keep their hands off secrets.** An agent asks before it reads or copies a secret, and the owner does the steps that handle keys (unsealing, the admin token).

### Consequences
**Positive:**
- Rotation, audit logging and dynamic secrets come with the software, with no licence to renew or lose.
- No long-lived secrets-manager password sits in GitHub any more.
- Fully open source, so no vendor can take features away later.

**Negative / accepted tradeoffs:**
- **One key to lose.** OpenBao unlocks itself at startup with a single key. If that key is lost, every secret is lost, backups included, so it lives in the owner's password manager as well as GitHub.
- **Rotation isn't free everywhere.** OpenBao rotates database passwords itself. Random app tokens still need a small scheduled job, and encryption keys can't be rotated at all without losing the data they protect.
- **Secrets live in two places until the move is done.** A change has to be made in both.
- **More to learn.** OpenBao has more concepts (seals, policies, roles) than Infisical.
