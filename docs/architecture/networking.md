# Networking

Traffic can reach a service in three ways, and the service's compose file decides which ones apply to it:

| Path | Who can use it | How a service opts in |
|---|---|---|
| **Cloudflare tunnel** | Anyone on the internet | A `cloudflare.tunnel.hostname` label (and `cloudflare.tunnel.port`) |
| **Tailscale** (optional) | Devices signed in to the owner's tailnet | A `tailscale/tailscale` sidecar container in the same compose file |
| **Host loopback / LAN** | The host itself (and the LAN, for ports bound to `0.0.0.0`) | A `ports:` entry |

Which service uses which path is listed in the [system overview](overview.md#who-can-reach-what).

How a request reaches an owner-only service, compared with a public one: [tailscale-how-it-works.html](../diagrams/tailscale-how-it-works.html) (open in a browser).

## Public: the Cloudflare tunnel

`cloudflared` is installed directly on the host (not in a container) and runs as the user unit `cloudflared.service`. It keeps an outbound connection to Cloudflare, and Cloudflare sends each public hostname's requests back down it to a port on the host. There is no reverse proxy in between: the tunnel's `ingress` rules route by hostname straight to `localhost:<port>`. A system `nginx` package is installed on the host but unused. Don't route anything through it.

### Routes come from labels

[`cloudflared-sync.sh`](../../self-host/infra/scripts/cloudflared-sync.sh) (the `cloudflared-sync.service` user unit) checks the running containers every 30 seconds. For each container that has both labels it writes an ingress rule, creates the DNS record, and restarts `cloudflared` when the set changed:

```yaml
labels:
  - cloudflare.tunnel.hostname=${S3_SUBDOMAIN:-s3}.${HOST:?HOST must be set}
  - cloudflare.tunnel.port=8333        # the host port the service is published on
  - cloudflare.tunnel.block-paths=^/+metrics   # optional: answer 404 publicly for these paths
```

- Hostnames are always `<subdomain>.<HOST>`. `HOST` is a repository variable, and each subdomain has a default that a `*_SUBDOMAIN` variable can override.
- The rules live between two marker comments in `~/.cloudflared/config.yml`. Anything outside the markers is yours to edit by hand. For a manual route, add an entry outside the block and run `cloudflared tunnel route dns <tunnel> <hostname>`.
- The sync never deletes a DNS record. After you un-publish a service, delete its record in the Cloudflare dashboard.
- Sync is opt-in: set the repository variable `CLOUDFLARED_SYNC_ENABLED=true`. How it works in detail is in the [scripts README](../../self-host/infra/scripts/README.md#automatic-cloudflare-tunnel-routing).

Setting the tunnel up the first time is part of [host setup](../setup/host-setup.md#2-cloudflare-tunnel).

## Owner-only: the host, plus Tailscale if you want it

Owner-only services are not on the internet by default. They always answer on the host, at `http://localhost:<port>` ([port map](#host-port-map)).

### Without Tailscale

Tailscale only adds access from your other devices. To skip it, leave `TS_TAILNET` and `TS_AUTHKEY` unset. Then:

- The deploys build their links from the localhost address instead of a tailnet name.
- The sidecar containers still start, but never join a tailnet, so they restart about once a minute. The services work without them.
- To open a service from another machine, forward its port over SSH, for example `ssh -L 4010:localhost:4010 <host>`. Ports not marked *loopback* in the port map also answer on the LAN.

### Tailscale sidecars

An owner-only service has a sidecar next to it ([ADR 005](../adrs/005-tailscale-for-owner-only-services.md)). The sidecar joins the tailnet as its own device, named after the service, and uses Tailscale Serve to proxy HTTPS on `https://<name>.<TS_TAILNET>` to the service by its compose name. Every sidecar is set up the same way:

- `TS_USERSPACE=true`, `cap_drop: ALL`, `no-new-privileges`, and small memory and PID limits.
- Advertises `tag:selfhost`. `TS_AUTHKEY` (OpenBao `secret/infra`) is used only on first join. After that, the device identity lives in the sidecar's state volume.
- Serve config is inline in the compose file (`configs:`), so the sidecar can't be `read_only`.

To add one, copy an existing sidecar block (for example `ts-n8n` in [`infra/n8n/docker-compose.yml`](../../self-host/infra/n8n/docker-compose.yml)) and change the name and the proxy target.

### Tailscale: one-time setup

Only if you want Tailscale. Do this once per tailnet. It covers every sidecar.

1. **Account and devices.** Sign up at tailscale.com (the free Personal plan is enough) with Google or GitHub, and turn on that account's two-step verification. Install the client on each device you will use.
2. **Names and certificates.** Admin console → DNS: turn on *MagicDNS* and *HTTPS Certificates*. Note the tailnet name (e.g. `tail1234.ts.net`).
3. **Policy.** Admin console → Access controls. Replace the default allow-all so only your own devices reach the tag, on 443 only:

   ```json
   {
     "tagOwners": { "tag:selfhost": ["autogroup:admin"] },
     "grants": [
       { "src": ["autogroup:member"], "dst": ["autogroup:self"], "ip": ["*"] },
       { "src": ["autogroup:member"], "dst": ["tag:selfhost"], "ip": ["tcp:443"] }
     ]
   }
   ```

   Tagged devices are never a source, so a sidecar cannot open connections to your devices.
4. **Auth key.** Settings → Keys → *Generate auth key*: reusable, not ephemeral, pre-approved, tagged `tag:selfhost`. Store it in OpenBao (`secret/infra`) as `TS_AUTHKEY`. It only matters again if a sidecar's state volume is lost. For a key that never expires, use an OAuth client (scope *Auth Keys: write*, tag `tag:selfhost`) and set `TS_AUTHKEY` to `<client secret>?ephemeral=false&preauthorized=true`. OpenBao's own sidecar can't read OpenBao before OpenBao is up, so it also needs `TS_AUTHKEY` as a GitHub secret ([OpenBao README](../../self-host/infra/openbao/README.md)).
5. **Tailnet name.** Set the repository variable `TS_TAILNET` to the name from step 2 and redeploy the stacks. Each sidecar shows up as a device in the admin console.

From a device that is not on the tailnet, these names don't resolve at all.

### Optional public switches

Grafana, Penpot, n8n and the SeaweedFS admin UI each have their own login. Each also has a tunnel label that renders only when its repository variable is exactly `true`:

| Variable | Publishes | Subdomain override |
|---|---|---|
| `GRAFANA_PUBLIC` | `grafana.<HOST>` | `GRAFANA_SUBDOMAIN` |
| `PENPOT_PUBLIC` | `penpot.<HOST>` | `PENPOT_SUBDOMAIN` |
| `N8N_PUBLIC` | `n8n.<HOST>` (the editor and its webhooks) | `N8N_SUBDOMAIN` |
| `S3_ADMIN_PUBLIC` | `s3-admin.<HOST>` | `S3_ADMIN_SUBDOMAIN` |

Set the variable, then re-run that stack's deploy workflow. The sidecar stays. Penpot and n8n each build their URLs from one name, so with the switch on, their tailnet name stops working. dsh, LiteLLM, the Hindsight UI and OpenBao have no switch on purpose: they were never meant to face the internet (ADR 005, rule 6).

### Monitoring from outside

An outside monitor can't reach a tailnet name. [`health-proxy`](../../self-host/infra/health-proxy/README.md) checks the owner-only services from the host and publishes only up or down for each, at `health.<HOST>/<secret>/<service>` (ADR 005, rule 7).

## Host port map

Every port a compose file publishes on the host. Check it before you pick a port for a new service, and add a row when you add one. To find them in the code: `grep -rn '"[0-9.:]*[0-9]*:[0-9]*"' self-host --include='docker-compose*.yml'`. *Loopback* means bound to `127.0.0.1` only.

| Host port | Service | Notes |
|---|---|---|
| 3030 | observability: Grafana | Tailscale `grafana`; tunnel only if `GRAFANA_PUBLIC=true` |
| 3080 | dsh | loopback, `DSH_PORT` |
| 3100 | observability: Loki | |
| 3101 | tradecraft dev frontend | loopback, `docker-compose.override.yml` only |
| 4010 | LiteLLM | loopback, `LITELLM_PORT` |
| 4317 / 4318 | observability: Tempo OTLP gRPC / HTTP | |
| 5000 | registry | |
| 5435 / 8081 | tradecraft dev: Postgres / backend | loopback, `docker-compose.override.yml` only |
| 5678 | n8n | Tailscale `n8n`; tunnel only if `N8N_PUBLIC=true` |
| 6379 / 16379 | portfolio Redis (dev / prod) | |
| 8025 | penpot Mailpit UI | |
| 8082 | observability: cAdvisor | |
| 8085 / 8086 | portfolio backend / frontend (dev) | |
| 8087 / 18087 | ezbookkeeping (local / prod) | loopback, `EZB_PORT`; Tailscale `ezbookkeeping` |
| 8200 | openbao | loopback; Tailscale `openbao` |
| 8333 | seaweedfs S3 API | loopback, tunnel |
| 8888 | hindsight API + MCP | loopback, tunnel |
| 9001 | penpot | Tailscale `penpot`; tunnel only if `PENPOT_PUBLIC=true`; `PENPOT_PORT` |
| 9090 | observability: Prometheus | |
| 9999 | hindsight Control Plane UI | loopback; Tailscale `memory-ui` |
| 18085 / 18086 | portfolio backend / frontend (prod) | tunnel |
| 18090 | tradecraft (prod) | loopback, tunnel |
| 18095 | health-proxy | loopback, tunnel; `HEALTH_PORT` |
| 23646 | seaweedfs admin UI | loopback; Tailscale `s3-admin`; tunnel only if `S3_ADMIN_PUBLIC=true` |
