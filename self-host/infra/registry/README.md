# registry

A private Docker registry ([Distribution](https://distribution.github.io/distribution/), `registry:3`, pinned). Every image built in this repo goes here instead of to Docker Hub: the portfolio backend and frontend, Tradecraft, n8n, and dsh with its gateway and egress proxy.

- **Address:** `localhost:5000` on the host (`REGISTRY_HOST`, default `localhost:5000`). It is not on the tunnel or the tailnet: only the host's runner and Docker daemon use it.
- **Auth:** htpasswd, bcrypt. *Deploy Infra - Registry* regenerates `auth/htpasswd` on every run from the OpenBao (`secret/infra`) values `REGISTRY_USERNAME` and `REGISTRY_PASSWORD`. Build and deploy workflows log in with the same pair. The password changes every Sunday 02:00 UTC, or on demand (Run workflow, tick *Rotate secrets*; [rotation](../openbao/README.md#rotation)); the registry rereads the file without a restart, and every workflow reads the current value from OpenBao.
- **Data:** the named volume `registry_data`, included in the nightly infra backup. Everything in it can be rebuilt by re-running the build workflows.
- **Boot order:** started second, right after Infisical, because other stacks pull from it ([scripts README](../scripts/README.md#why-the-registry-starts-second)). An unauthenticated `/v2/` request returns 401 even when the registry is up.
- **Tags:** CI pushes `:latest` only. Rolling an app back means reverting the commit and letting CI rebuild.

Deployed by `deploy-infra-registry.yml` when this folder changes.
