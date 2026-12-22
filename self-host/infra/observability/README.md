# Observability

Shared infra, used across the host. See the [system overview](../../../docs/architecture/overview.md).

## What this runs

Phase 1 + Phase 2 of a planned full LGTM (Loki/Grafana/Tempo/Mimir) observability stack. Phase 1 (log/metric collection for infra/host debugging) shipped first; Phase 2 adds Tempo (distributed tracing) now that the portfolio app is instrumented with OpenTelemetry — see "Phase 2" below. Mimir (long-term metrics storage beyond Prometheus's local retention) stays deferred.

Seven services. Loki/Prometheus/cAdvisor/node-exporter/Grafana are all on this project's own implicit default Docker network so they reach each other by service name; Tempo is reached from *outside* this Compose project (by the portfolio backend/frontend) via its host-published port instead — see the `tempo` service comment in `docker-compose.yml` for why (this repo has never used a shared/external Docker network for cross-project traffic; every such connection goes through a host-published port):

| Service | Role | Host port |
|---|---|---|
| **Loki** | Log aggregation backend, filesystem storage, 14-day retention (matches this repo's existing `BACKUP_RETENTION_DAYS` default elsewhere) | `3100` |
| **Promtail** | Ships every container's Docker logs to Loki via Docker service discovery (`/var/run/docker.sock`, read-only) — no per-service config needed, new containers are picked up automatically | not exposed (Loki-push only) |
| **Prometheus** | Scrapes and stores metrics from cAdvisor + node-exporter + the portfolio backend's `/metrics` | `9090` |
| **cAdvisor** | Per-container resource metrics (CPU/memory/network/disk) for every container on the host | `8082` (has its own basic web UI) — not `8080`, its own default: this host's Cloudflare Tunnel already routes an unrelated project to `localhost:8080` |
| **node-exporter** | Host-level metrics (CPU/memory/disk/network of the host itself, not just containers). Runs with `pid: host` — a standard, documented requirement for this exporter to read accurate host process/network state, not a custom elevated-privilege choice for this repo | not exposed (Prometheus-scrape only) |
| **Tempo** | Distributed tracing backend, single-binary mode, local filesystem storage, 14-day retention. Receives OTLP traces from the portfolio backend/frontend | `4317` (OTLP gRPC), `4318` (OTLP HTTP) - query API (3200) is internal-only, reached by Grafana over this project's Docker network, not published to the host |
| **Grafana** | Dashboards — pre-provisioned with the Prometheus + Loki + Tempo datasources (Tempo wired for trace-to-logs/metrics correlation) | `3030` — not `3000`, its own default: that's also the most common Next.js/React dev-server port, and would collide with running the portfolio frontend locally |

## One-time manual setup

Grafana ships with both datasources pre-wired (provisioned from `grafana/provisioning/`), but no dashboards — importing them is a two-minute manual step, same category as `cloudflared tunnel login` elsewhere in this repo (genuinely one-time, not worth scripting):

1. Log into Grafana (`http://localhost:3030` on the host, or `https://grafana.<tailnet>.ts.net` from your other devices through the `ts-grafana` sidecar, [ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md); also `https://grafana.<HOST>` if the repo variable `GRAFANA_PUBLIC=true`), `admin` / the current `GRAFANA_ADMIN_PASSWORD` in OpenBao. It changes every Sunday 01:00 UTC ([rotation](../openbao/README.md#rotation)), and every deploy sets Grafana's admin password back to the OpenBao value, so a password changed in Grafana's UI does not last.
2. **Dashboards → New → Import**, enter dashboard ID `1860` (Node Exporter Full) — covers host-level CPU/memory/disk/network.
3. Repeat with dashboard ID `14282` (cAdvisor / Docker Container & Host Metrics) — covers per-container resource usage.
4. For logs: **Explore** → select the **Loki** datasource → query `{container=~".+"}` to confirm logs are flowing, then build/save a dashboard panel as needed.

The three Hindsight dashboards (API Service, LLM Metrics, Operations) are the exception: they are provisioned from `grafana/provisioning/dashboards/hindsight-*.json`, copied unchanged from [vectorize-io/hindsight `monitoring/grafana/dashboards`](https://github.com/vectorize-io/hindsight/tree/main/monitoring/grafana/dashboards). Re-copy them when bumping Hindsight's pinned version. Hindsight is scraped as job `hindsight` and sends traces to Tempo over OTLP HTTP (`4318`).

## Phase 2

Tempo is now live — the portfolio backend and frontend are instrumented with OpenTelemetry and export traces to it over OTLP gRPC (`localhost:4317`). No dashboard-building was done as part of wiring it up; use Grafana's **Explore** tab with the Tempo datasource (search by `service.name = portfolio-backend` or `portfolio-frontend`), and use a trace's "Logs for this span" link to jump to the matching Loki log line via the `trace_id` field the backend now logs.

Promtail is deprecated upstream in favour of [Grafana Alloy](https://grafana.com/docs/alloy/). It still works, and replacing it is on the backlog.

Mimir (long-term metrics storage beyond Prometheus's local retention) stays deferred — nothing at this app's traffic scale needs more than Prometheus's local `PROMETHEUS_RETENTION` window.

## Deploy

Deployed automatically by [`.github/workflows/deploy-infra-observability.yml`](../../../.github/workflows/deploy-infra-observability.yml) whenever `self-host/infra/observability/**` changes on `main` — copies the whole directory (compose file, `loki-config.yaml`, `promtail-config.yaml`, `prometheus.yml`, `tempo.yaml`, `grafana/provisioning/`) to the host, then `docker compose up -d`. Also started on host boot: `self-host/infra/scripts/wsl-startup.sh` auto-discovers any `self-host/infra/*/docker-compose.yml`, so no separate registration step is needed there.

**Before first deploy:** set `GRAFANA_ADMIN_PASSWORD` in OpenBao (same mechanism as every other infra secret — see [ADR 007](../../../docs/adrs/007-openbao-instead-of-infisical.md)). Weekly rotation replaces it after that. No fallback default — the deploy fails loudly if it's missing, deliberately, same convention as `REGISTRY_HOST`/`REGISTRY_USERNAME`/`REGISTRY_PASSWORD`.
