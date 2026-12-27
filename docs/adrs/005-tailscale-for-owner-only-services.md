# ADR 005: Tailscale for Owner-Only Services

**Date:** 2026-12-09
**Status:** Accepted. Supersedes the access layer of [ADR 004](./004-dsh-isolation-and-access.md) (rule 4 and the origin-check consequence); its isolation and key-custody rules stand.

### Context
Three services hold full control of something and are meant for the owner alone: dsh (a shell), the LiteLLM hub's admin UI (every tool token), and Hindsight's Control Plane UI (the memory API key). They were published on the internet through the Cloudflare tunnel, each behind its own Cloudflare Access application (email one-time PIN), and `cloudflared` checked each request's Access token against the application's Audience (AUD) tag.

That works, but every owner-only service cost an Access application, two labels, two repository variables and a section of setup steps, and the hostname was still public: the protection was a policy on Cloudflare's edge, and a deleted or mis-scoped policy meant exposure (hence the AUD check as a second lock). The email PIN is also a single factor (ADR 004).

### Options Considered
1. **Keep Cloudflare Access + AUD.** Works, costs the above per service, stays public.
2. **Cloudflare WARP + private routes over the existing tunnel.** Private and no new vendor, but a heavier client and policy setup for one person.
3. **Headscale (self-hosted Tailscale control server).** Same clients, no SaaS. But it needs its own public URL and would run on the same host it protects, so a down host means no new device can join or re-authenticate. Another service to upgrade and back up, for one user.
4. **NetBird or Pangolin, self-hosted.** NetBird is a full stack (several services plus an OIDC provider). Pangolin replaces the tunnel + Access pair with a reverse proxy on a VPS, which keeps services public rather than private.
5. **Tailscale (SaaS control plane), one sidecar per service.** Chosen.

### Decision
1. **Owner-only services are not on the internet.** Each gets a `tailscale/tailscale` sidecar in its own compose file that joins the tailnet as its own device (`dsh`, `litellm`, `memory-ui`; then `grafana`, `penpot`, `s3-admin`; then `n8n`, `infisical`) and serves HTTPS with Tailscale Serve to tailnet devices only, proxying to the service by its compose name. No Funnel. The Cloudflare tunnel keeps only what has to be public.
2. **Sidecars carry no privileges.** Userspace networking, `cap_drop: ALL`, `no-new-privileges`, small memory and PID limits. In dsh's stack they sit on `edge` only, so the agent (on `sandbox`) cannot reach them.
3. **Tagged devices, one auth secret.** Each sidecar advertises `tag:selfhost`. `TS_AUTHKEY` (an OAuth client secret or a reusable tagged auth key, Infisical `prod`) is needed only on first join: the device identity then lives in the sidecar's state volume. Tagged devices have key expiry off.
4. **The tailnet name is a plain repository variable.** `TS_TAILNET` (e.g. `tail1234.ts.net`) drives dsh's trusted host, LiteLLM's `PROXY_BASE_URL`, Penpot's `PENPOT_PUBLIC_URI`, n8n's `N8N_HOST` and the dsh launch link.
5. **The Access origin check is retired.** `cloudflared-sync.sh` no longer writes `originRequest.access`. A container that still carries the old `access-aud` / `access-team` labels is refused (left unrouted, warning logged), so a stale container can never be published without the check it was written to expect.
6. **Services with their own login may also be public, per service, off by default.** Grafana, Penpot, n8n and the SeaweedFS admin UI keep a conditional tunnel label that renders only when the repo variable `GRAFANA_PUBLIC`, `PENPOT_PUBLIC`, `N8N_PUBLIC` or `S3_ADMIN_PUBLIC` is exactly `true`; the sync script skips an empty label. The sidecar stays either way, except that Penpot and n8n build their URLs from one name (`PENPOT_PUBLIC_URI`, `N8N_HOST`), which follows the public name when their switch is on. dsh, LiteLLM, memory-ui and Infisical get no such switch: without the retired Access check they would be on the internet with no gate (memory-ui has no login at all), and Infisical holds every other secret, so without Tailscale they stay on the host loopback. Turning a switch off removes the route; the DNS record is left for you to delete.
7. **Up/down status may be public; the services may not.** (Added 2026-12-27.) `health.<HOST>` answers only `service-up` or `service-down` for each service listed in [`health-proxy`](../../self-host/infra/health-proxy/README.md), behind a secret path, so a monitor outside this host can watch owner-only services without joining the tailnet. It never forwards a request to a service or returns a service's response. It is two containers: the checker reaches the host loopback but accepts no connections, and the status server the internet reaches can only read the checker's results.

dsh keeps two independent layers, as ADR 004 requires: tailnet membership (Google or GitHub sign-in with their second factor) is the identity layer, and dsh's own cookie is the backstop.

### Consequences
**Positive:**
- Seven hostnames leave the public internet (`dsh`, `litellm`, `memory-ui`, then `grafana`, `penpot`, `s3-admin`, then `n8n`), and Infisical, never public, becomes reachable from your devices. There is no edge policy to delete or mis-scope.
- Adding the next owner-only service is one sidecar block, with no dashboard steps.
- Services that have their own login moved too (Grafana, Penpot, the SeaweedFS admin UI): a login on the internet still faces password guessing and any pre-auth bug in the app, and Penpot's config leaves sign-up open. Off the internet, none of that is reachable.
- Still public on purpose: `kuma` (a published status page; removed 2026-12-27 for an outside monitor, rule 7), the `s3` and `memory` APIs (keyed, called from outside; `s3` also serves the portfolio's presigned resume links), `portfolio`, `tradecraft`. n8n webhooks moved with n8n: outside services can no longer call them unless `N8N_PUBLIC=true`.
- Login is the identity provider's, with its second factor, instead of an email PIN.
- About 30 lines of label validation and four of its tests are gone.

**Negative / accepted tradeoffs:**
- **Every device needs the Tailscale client.** A borrowed or locked-down machine cannot reach these services. The loopback URLs on the host still work.
- **Tailscale's control plane is a SaaS dependency.** It sees device metadata, not traffic. If it is down, existing connections keep working; new logins wait.
- **Sidecars are not `read_only`.** Compose cannot mount an inline config into a read-only container. They hold no secret besides their own device key.
- **The tailnet's default policy allows all to all.** Tighten it so only your own devices reach `tag:selfhost` on 443 and tagged devices start nothing. See the README of each stack.
- **Checked on the live tailnet:** all three sidecars join and get certificates; dsh `/api` answers 401, not 403, so Serve keeps the `Host` its fence needs; the Hindsight UI works behind Serve. Not yet checked: LiteLLM's OAuth redirect on the `ts.net` name.
- **The host PC itself needs WSL's MTU raised.** WSL gives `eth0` the smallest MTU of any Windows adapter, 1280 once Tailscale is on Windows, so the sidecars' WireGuard packets stop fitting and `*.ts.net` stalls from that PC only. `wsl-startup.sh` sets it back to 1500 at boot.
- **The health path is obscurity, not access control** (rule 7). Whoever has it, UptimeRobot and Cloudflare included, sees which services are up. An attacker running code in the status server could fake results and try the host ports bound to `0.0.0.0` (Grafana, n8n and so on), but not the loopback ones, the LAN or the internet.
- **Health checks bypass the sidecars.** They use the host port, so a service whose sidecar is broken still counts as up.
- **Diagrams of ADR 004** (`dsh-stack-trust-zones`, `dsh-new-device-login`) still show Cloudflare Access; they record that decision.

### Related
- [ADR 004](./004-dsh-isolation-and-access.md): isolation and key custody for dsh, unchanged.
- [`docs/diagrams/tailscale-how-it-works.html`](../diagrams/tailscale-how-it-works.html): how a request reaches these services.
- [`self-host/infra/dsh/README.md`](../../self-host/infra/dsh/README.md), [`self-host/infra/hindsight/README.md`](../../self-host/infra/hindsight/README.md): setup steps.
