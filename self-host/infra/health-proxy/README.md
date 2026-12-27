# health-proxy

Tells an outside monitor (UptimeRobot) whether the owner-only services are up, without letting it reach them ([ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md), rule 7). A monitor on this host would go down with it, which is why this replaced Uptime Kuma.

```
UptimeRobot → Cloudflare tunnel → status ──reads──▶ results ◀──writes── checker → services on the host loopback
```

- **checker** runs on the host network, because the services listen on the host loopback. It accepts no connections. Every minute it checks each line of [`services.txt`](services.txt) and writes `up` or `down`.
- **status** is what the internet reaches. It isn't on the host network, can't open connections to the internet or the LAN, and mounts the results read-only.

**Address:** `https://health.<HOST>/<HEALTH_TOKEN>/<service>` (`HEALTH_SUBDOMAIN` to change the name), and `http://127.0.0.1:18095/...` on the host.

| Answer | Meaning |
|---|---|
| `200 service-up` | The last check passed |
| `503 service-down` | The last check failed, or is over 3 minutes old (the checker stopped) |
| `404 not-found` | Wrong token, unknown service, or no check has finished since the start |

## Set up

1. Generate a token with `openssl rand -hex 32` and add it to OpenBao (`secret/infra`) as `HEALTH_TOKEN`. The deploy stops without it.
2. Run **Deploy Infra - Health Proxy**.
3. In UptimeRobot, add one HTTP monitor per line of `services.txt`. Don't create a public status page: monitor URLs contain the token.

Services that are already public (portfolio, tradecraft, the Hindsight API) need no entry here. Monitor their own URLs.

## Change

- **Add or remove a service:** edit `services.txt`, push, then add or delete its monitor.
- **The token leaked:** replace `HEALTH_TOKEN` in OpenBao, re-run the deploy, and update the monitor URLs. A leak shows which services are up and nothing else. It isn't in the weekly rotation, because UptimeRobot has to be updated with it.

## What it doesn't see

- The checks go straight to the host port, so a broken Tailscale sidecar goes unnoticed.
- `penpot` checks only the frontend. Its backend isn't published on the host.

Test with `make test-infra`. Deployed by `deploy-infra-health-proxy.yml` when this folder changes (not for `.md` files).
