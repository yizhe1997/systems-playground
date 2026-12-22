"""Run a command with the secrets in OpenBao's secret/infra as environment variables.

Drop-in for `infisical run --env=prod -- <command>` in deploy workflows:

    python3 self-host/infra/openbao/bao-run.py -- bash -c '...'

In a GitHub Actions job with `permissions: id-token: write` it logs in with the job's OIDC token
as role "deploy" (read-only, this repo's main branch only). Outside Actions, set BAO_TOKEN.
Inside Actions every secret value is registered with ::add-mask:: first, so an accidental echo shows ***.
By hand on the host (see the README): read -rsp "OpenBao token: " BAO_TOKEN; export BAO_TOKEN
    python3 ~/infra/openbao/bao-run.py -- docker compose up -d
A variable the job already sets wins over a secret of the same name; the clash is named, not shown.

Postgres passwords OpenBao manages (database/static-roles/<name>) arrive as <NAME>_POSTGRES_PASSWORD and
win over a copy in secret/infra.

Rotation, before the command runs (logs in as role "rotate" instead of "deploy"):
    --rotate NAME[:PREFIX]
                       give secret/infra NAME a new random value (64 characters), after PREFIX if
                       one is given (LITELLM_MASTER_KEY:sk- for LiteLLM's sk- keys)
    --rotate-db USER:CONTAINER:DATABASE
                       have OpenBao change the password of Postgres user USER. The first time, it
                       brings the database under OpenBao: it creates OpenBao's own superuser
                       "openbao" in it (over docker exec, so the container must be on the
                       openbao-databases network) and hands it over; then only OpenBao knows it.
"""
import base64
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request

IN_ACTIONS = os.environ.get("GITHUB_ACTIONS") == "true"

ADDR = os.environ.get("BAO_ADDR", "http://127.0.0.1:8200")
SECRET_PATH = os.environ.get("BAO_SECRET_PATH", "secret/data/infra")


def call(url, token=None, body=None, headers=None, method=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    if token:
        req.add_header("X-Vault-Token", token)
    with urllib.request.urlopen(req, timeout=15) as r:
        raw = r.read()
        return json.loads(raw) if raw else {}


def db_passwords(token):
    try:
        roles = call(f"{ADDR}/v1/database/static-roles?list=true", token=token)["data"]["keys"]
    except urllib.error.HTTPError as e:
        if e.code == 403:
            print("bao-run: can't list database/static-roles (403), so no managed Postgres passwords")
        if e.code in (403, 404):  # 404: no database engine, or no roles yet
            return {}
        raise
    return {r.upper().replace("-", "_") + "_POSTGRES_PASSWORD":
            call(f"{ADDR}/v1/database/static-creds/{r}", token=token)["data"]["password"] for r in roles}


def bring_under_openbao(token, user, container, database):
    # A random first password for "openbao", replaced by rotate-root straight away. It goes to psql
    # on stdin and to OpenBao in the request body, never on a command line.
    pw = base64.b64encode(os.urandom(32)).decode().translate(str.maketrans("", "", "/+="))
    sql = ("DO $$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'openbao') THEN "
           "CREATE ROLE openbao LOGIN SUPERUSER; END IF; END $$;\n"
           f"ALTER ROLE openbao PASSWORD '{pw}';\n")
    subprocess.run(["docker", "exec", "-i", container, "psql", "-q", "-v", "ON_ERROR_STOP=1",
                    "-U", user, "-d", database], input=sql.encode(), check=True, stdout=subprocess.DEVNULL)
    call(f"{ADDR}/v1/database/config/{user}", token=token, method="POST", body={
        "plugin_name": "postgresql-database-plugin",
        "connection_url": f"postgresql://{{{{username}}}}:{{{{password}}}}@{container}:5432/{database}?sslmode=disable",
        "username": "openbao", "password": pw, "allowed_roles": [user]})
    call(f"{ADDR}/v1/database/rotate-root/{user}", token=token, body={}, method="POST")
    # Creating the role changes USER's password at once. rotation_period is only a backstop: the app's
    # deploy rotates weekly and restarts the app, which a rotation OpenBao did alone would not.
    call(f"{ADDR}/v1/database/static-roles/{user}", token=token, method="POST",
         body={"db_name": user, "username": user, "rotation_period": "8760h"})


def rotate_db(token, spec):
    parts = spec.split(":")
    if len(parts) != 3 or not all(parts):
        sys.exit(f"bao-run: --rotate-db wants USER:CONTAINER:DATABASE, got {spec!r}")
    user = parts[0]
    try:
        call(f"{ADDR}/v1/database/static-roles/{user}", token=token)
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        bring_under_openbao(token, *parts)
        print(f"bao-run: OpenBao now manages the Postgres password of {user}")
        return
    call(f"{ADDR}/v1/database/rotate-role/{user}", token=token, body={}, method="POST")
    print(f"bao-run: rotated the Postgres password of {user}")


def login(role):
    if os.environ.get("BAO_TOKEN"):
        return os.environ["BAO_TOKEN"]
    url, gh = os.environ.get("ACTIONS_ID_TOKEN_REQUEST_URL"), os.environ.get("ACTIONS_ID_TOKEN_REQUEST_TOKEN")
    if not url or not gh:
        sys.exit("bao-run: no BAO_TOKEN and no GitHub OIDC token (does the job have `id-token: write`?)")
    jwt = call(url + "&audience=openbao", headers={"Authorization": "bearer " + gh})["value"]
    print("::add-mask::" + jwt)  # only reached inside Actions
    token = call(f"{ADDR}/v1/auth/jwt/login", body={"role": role, "jwt": jwt})["auth"]["client_token"]
    print("::add-mask::" + token)
    return token


def main(argv):
    usage = "usage: bao-run.py [--rotate NAME] [--rotate-db ROLE] ... -- <command> [args...]"
    if "--" not in argv or argv.index("--") == len(argv) - 1:
        sys.exit(usage)
    opts, cmd = argv[:argv.index("--")], argv[argv.index("--") + 1:]
    pairs = list(zip(opts[::2], opts[1::2]))
    if len(opts) % 2 or any(k not in ("--rotate", "--rotate-db") for k, _ in pairs):
        sys.exit(usage)
    prefixes = dict(v.partition(":")[::2] for k, v in pairs if k == "--rotate")
    rotate = list(prefixes)
    db_specs = [v for k, v in pairs if k == "--rotate-db"]

    token = login(os.environ.get("BAO_ROLE") or ("rotate" if pairs else "deploy"))
    secrets = call(f"{ADDR}/v1/{SECRET_PATH}", token=token)["data"]["data"]
    missing = [n for n in rotate if n not in secrets]
    if missing:  # a typo would otherwise add a new, unused secret
        sys.exit("bao-run: not in secret/infra, so not rotated: " + ", ".join(missing))
    if rotate:
        new = {n: prefixes[n] + base64.b64encode(os.urandom(48)).decode() for n in rotate}
        call(f"{ADDR}/v1/{SECRET_PATH}", token=token, body={"data": new}, method="PATCH",
             headers={"Content-Type": "application/merge-patch+json"})
        secrets.update(new)
        print("bao-run: rotated " + ", ".join(rotate))
    for spec in db_specs:
        rotate_db(token, spec)
    secrets.update(db_passwords(token))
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
    main(sys.argv[1:])
