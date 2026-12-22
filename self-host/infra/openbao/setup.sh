#!/usr/bin/env bash
# One-time OpenBao setup, run by the owner on the host after `bao operator init`:
#   bash ~/infra/openbao/setup.sh   (or from a checkout: bash self-host/infra/openbao/setup.sh)
# Asks for the root token without echoing it. Safe to re-run: every step overwrites or skips.
#
# Sets up:
#   - KV v2 at secret/            (where the secrets live)
#   - JWT auth trusting GitHub    (deploy jobs log in with GitHub's OIDC token, no stored secret)
#   - policy + role "deploy"      (read secret/*, only from this repo's main branch)
#   - policy + role "rotate"      (deploy's reads, plus rotating; only scheduled or by-hand runs on main)
#   - the database engine         (on; bao-run.py --rotate-db brings each database under it)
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

DEPLOY_HCL='
path "secret/data/*"            { capabilities = ["read"] }
path "secret/metadata/*"        { capabilities = ["read", "list"] }
path "database/static-roles"    { capabilities = ["list"] }
path "database/static-creds/*"  { capabilities = ["read"] }'
echo "$DEPLOY_HCL" | bao policy write deploy -
{ echo "$DEPLOY_HCL"; echo '
path "secret/data/infra"        { capabilities = ["read", "patch"] }
path "database/rotate-role/*"   { capabilities = ["update"] }
path "database/config/*"        { capabilities = ["create", "update", "read"] }
path "database/rotate-root/*"   { capabilities = ["update"] }
path "database/static-roles/*"  { capabilities = ["create", "update", "read"] }'; } | bao policy write rotate -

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

# Rotating writes, so it gets its own role, and only a scheduled or by-hand (Run workflow) run gets it:
# a push to main can deploy but never rotate.
bao write auth/jwt/role/rotate - <<JSON
{
  "role_type": "jwt",
  "user_claim": "repository",
  "bound_audiences": ["openbao"],
  "bound_claims": {"repository": "$REPO", "ref": "refs/heads/main", "event_name": ["schedule", "workflow_dispatch"]},
  "token_policies": ["rotate"],
  "token_ttl": "15m",
  "token_max_ttl": "30m"
}
JSON

bao secrets list -format=json | grep -q '"database/"' || bao secrets enable database

# The one-off copy from Infisical is done (2026-12-22); its role deleted itself. Drop the policy too.
bao policy delete migrate >/dev/null

echo "Done. Deploy jobs log in as role 'deploy', scheduled and by-hand rotations as 'rotate'."
