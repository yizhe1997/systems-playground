"""Run a command with the secrets in OpenBao's secret/infra as environment variables.

Drop-in for `infisical run --env=prod -- <command>` in deploy workflows:

    python3 self-host/infra/openbao/bao-run.py -- bash -c '...'

In a GitHub Actions job with `permissions: id-token: write` it logs in with the job's OIDC token
as role "deploy" (read-only, this repo's main branch only). Outside Actions, set BAO_TOKEN.
Inside Actions every secret value is registered with ::add-mask:: first, so an accidental echo shows ***.
By hand on the host (see the README): read -rsp "OpenBao token: " BAO_TOKEN; export BAO_TOKEN
    python3 ~/infra/openbao/bao-run.py -- docker compose up -d
A variable the job already sets wins over a secret of the same name; the clash is named, not shown.
"""
import json
import os
import sys
import urllib.request

IN_ACTIONS = os.environ.get("GITHUB_ACTIONS") == "true"

ADDR = os.environ.get("BAO_ADDR", "http://127.0.0.1:8200")
ROLE = os.environ.get("BAO_ROLE", "deploy")
SECRET_PATH = os.environ.get("BAO_SECRET_PATH", "secret/data/infra")


def call(url, token=None, body=None, headers=None):
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body else None, headers=headers or {})
    if token:
        req.add_header("X-Vault-Token", token)
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.load(r)


def login():
    if os.environ.get("BAO_TOKEN"):
        return os.environ["BAO_TOKEN"]
    url, gh = os.environ.get("ACTIONS_ID_TOKEN_REQUEST_URL"), os.environ.get("ACTIONS_ID_TOKEN_REQUEST_TOKEN")
    if not url or not gh:
        sys.exit("bao-run: no BAO_TOKEN and no GitHub OIDC token (does the job have `id-token: write`?)")
    jwt = call(url + "&audience=openbao", headers={"Authorization": "bearer " + gh})["value"]
    print("::add-mask::" + jwt)  # only reached inside Actions
    token = call(f"{ADDR}/v1/auth/jwt/login", body={"role": ROLE, "jwt": jwt})["auth"]["client_token"]
    print("::add-mask::" + token)
    return token


def main(argv):
    if "--" not in argv or argv.index("--") == len(argv) - 1:
        sys.exit("usage: bao-run.py -- <command> [args...]")
    cmd = argv[argv.index("--") + 1:]
    secrets = call(f"{ADDR}/v1/{SECRET_PATH}", token=login())["data"]["data"]
    if IN_ACTIONS:  # outside Actions these lines would just print the secrets
        for value in secrets.values():
            for line in str(value).splitlines():
                if line.strip():
                    print("::add-mask::" + line)
    clashes = sorted(k for k in secrets if k in os.environ)
    if clashes:
        print("bao-run: job env already sets " + ", ".join(clashes) + "; keeping the job's value")
    sys.stdout.flush()
    env = {**{k: str(v) for k, v in secrets.items()}, **os.environ}
    os.execvpe(cmd[0], cmd, env)


if __name__ == "__main__":
    main(sys.argv)
