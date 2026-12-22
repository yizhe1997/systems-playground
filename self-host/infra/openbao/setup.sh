#!/usr/bin/env bash
# One-time OpenBao setup, run by the owner on the host after `bao operator init`:
#   bash ~/infra/openbao/setup.sh   (or from a checkout: bash self-host/infra/openbao/setup.sh)
# Asks for the root token without echoing it. Safe to re-run: every step overwrites or skips.
#
# Sets up:
#   - KV v2 at secret/            (where the secrets live)
#   - JWT auth trusting GitHub    (deploy jobs log in with GitHub's OIDC token, no stored secret)
#   - policy + role "deploy"      (read secret/*, only from this repo's main branch)
set -euo pipefail

REPO="${REPO:-yizhe1997/systems-playground}"

read -rsp "OpenBao root token: " BAO_TOKEN; echo
export BAO_TOKEN
BAO_CONTAINER="${BAO_CONTAINER:-openbao}"
bao() { docker exec -i -e BAO_TOKEN -e BAO_ADDR=http://127.0.0.1:8200 "$BAO_CONTAINER" bao "$@"; }

bao secrets list -format=json | grep -q '"secret/"' || bao secrets enable -path=secret kv-v2
bao auth list -format=json | grep -q '"jwt/"' || bao auth enable jwt

bao write auth/jwt/config \
  oidc_discovery_url="https://token.actions.githubusercontent.com" \
  bound_issuer="https://token.actions.githubusercontent.com"

bao policy write deploy - <<'HCL'
path "secret/data/*"     { capabilities = ["read"] }
path "secret/metadata/*" { capabilities = ["read", "list"] }
HCL

# Deploy jobs ask GitHub for a token with audience "openbao". Bound to this repo's main branch,
# so pull requests and forks can't log in.
bao write auth/jwt/role/deploy - <<JSON
{
  "role_type": "jwt",
  "user_claim": "repository",
  "bound_audiences": ["openbao"],
  "bound_claims": {"repository": "$REPO", "ref": "refs/heads/main"},
  "token_policies": ["deploy"],
  "token_ttl": "15m",
  "token_max_ttl": "30m"
}
JSON

# One-off: lets the "Migrate Secrets to OpenBao" workflow, and only that workflow on main, write
# secret/infra. The workflow deletes this role as its last step; re-running setup.sh re-creates it.
# Remove this block once Infisical is retired.
bao policy write migrate - <<'HCL'
path "secret/data/infra"      { capabilities = ["create", "update", "read"] }
path "auth/jwt/role/migrate"  { capabilities = ["delete"] }
HCL
bao write auth/jwt/role/migrate - <<JSON
{
  "role_type": "jwt",
  "user_claim": "repository",
  "bound_audiences": ["openbao"],
  "bound_claims": {
    "repository": "$REPO",
    "ref": "refs/heads/main",
    "workflow_ref": "$REPO/.github/workflows/migrate-secrets-to-openbao.yml@refs/heads/main"
  },
  "token_policies": ["migrate"],
  "token_ttl": "10m",
  "token_max_ttl": "10m"
}
JSON

echo "Done. Deploy jobs can now log in as role 'deploy'."
