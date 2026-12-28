# Observability

Shared infra, used across the host. See the [system overview](../../../docs/architecture/overview.md).

## What this runs

Phase 1 + Phase 2 of a planned full LGTM (Loki/Grafana/Tempo/Mimir) observability stack. Phase 1 (log/metric collection for infra/host debugging) shipped first; Phase 2 adds Tempo (distributed tracing) now that the portfolio app is instrumented with OpenTelemetry — see "Phase 2" below. Mimir (long-term metrics storage beyond Prometheus's local retention) stays deferred.

Seven services. Loki/Prometheus/cAdvisor/node-exporter/Grafana are all on this project's own implicit default Docker network so they reach each other by service name; Tempo is reached from *outside* this Compose project (by the portfolio backend/frontend) via its host-published port instead — see the `tempo` service comment in `docker-compose.yml` for why (this repo has never used a shared/external Docker network for cross-project traffic; every such connection goes through a host-published port):

| Service | Role | Host port |
|---|---|---|
| **Loki** | Log aggregation backend, filesystem storage, 14-day retention (matches this repo's existing `BACKUP_RETENTION_DAYS` default elsewhere) | `3100` |
| **Promtail** | Ships every container's Docker logs to Loki via Docker service discovery (`/var/run/docker.sock`, read-only) — no per-service config needed, new containers are picked up automatically | not exposed (Loki-push only) |
| **Prometheus** | Scrapes and stores metrics from cAdvisor + node-exporter + the portfolio backend's and Hindsight's `/metrics` + the [AI server's hardware](#ai-server-hardware) | `9090` |
| **cAdvisor** | Per-container resource metrics (CPU/memory/network/disk) for every container on the host | `8082` (has its own basic web UI) — not `8080`, its own default: this host's Cloudflare Tunnel already routes an unrelated project to `localhost:8080` |
| **node-exporter** | Host-level metrics (CPU/memory/disk/network of the host itself, not just containers). Runs with `pid: host` — a standard, documented requirement for this exporter to read accurate host process/network state, not a custom elevated-privilege choice for this repo | not exposed (Prometheus-scrape only) |
| **Tempo** | Distributed tracing backend, single-binary mode, local filesystem storage, 14-day retention. Receives OTLP traces from the portfolio backend/frontend | `4317` (OTLP gRPC), `4318` (OTLP HTTP) - query API (3200) is internal-only, reached by Grafana over this project's Docker network, not published to the host |
| **Grafana** | Dashboards — pre-provisioned with the Prometheus + Loki + Tempo datasources (Tempo wired for trace-to-logs/metrics correlation) | `3030` — not `3000`, its own default: that's also the most common Next.js/React dev-server port, and would collide with running the portfolio frontend locally |

## One-time manual setup

Grafana ships with both datasources pre-wired (provisioned from `grafana/provisioning/`), but not every dashboard — importing the rest is a two-minute manual step, same category as `cloudflared tunnel login` elsewhere in this repo (genuinely one-time, not worth scripting):

1. Log into Grafana (`http://localhost:3030` on the host, or `https://grafana.<tailnet>.ts.net` from your other devices through the `ts-grafana` sidecar, [ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md); also `https://grafana.<HOST>` if the repo variable `GRAFANA_PUBLIC=true`), `admin` / the current `GRAFANA_ADMIN_PASSWORD` in OpenBao. It changes every Sunday 01:00 UTC ([rotation](../openbao/README.md#rotation)), and every deploy sets Grafana's admin password back to the OpenBao value, so a password changed in Grafana's UI does not last.
2. **Dashboards → New → Import**, enter dashboard ID `14282` (cAdvisor / Docker Container & Host Metrics) — covers per-container resource usage.
3. For logs: **Explore** → select the **Loki** datasource → query `{container=~".+"}` to confirm logs are flowing, then build/save a dashboard panel as needed.

These dashboards are provisioned, so they need no import:

- **Node Exporter Full**: CPU, memory, disk and network of this host and the AI server. Pick the machine with the `job` menu. From [grafana.com 1860](https://grafana.com/grafana/dashboards/1860), revision 46.
- **Nvidia GPU Overview** and **Nvidia GPU Metrics**: the AI server's cards, side by side and one at a time. From [nvidia_gpu_exporter v2.2.0](https://github.com/utkuozdemir/nvidia_gpu_exporter/tree/v2.2.0/docs/grafana).
- **Hindsight API Service, LLM Metrics and Operations**, described next.
- **Systems Playground Cost**: what this host and the AI server cost to run, [described below](#systems-playground-cost).

The Hindsight dashboards are provisioned from `grafana/provisioning/dashboards/hindsight-*.json`, copied unchanged from [vectorize-io/hindsight `monitoring/grafana/dashboards`](https://github.com/vectorize-io/hindsight/tree/main/monitoring/grafana/dashboards). Re-copy them when bumping Hindsight's pinned version. Hindsight is scraped as job `hindsight` and sends traces to Tempo over OTLP HTTP (`4318`).

## AI server hardware

Prometheus also reads two exporters on the [AI server](../hindsight/docs/hindsight-server-build-03.md), over the LAN:

| Exporter | Port | What it reports |
|---|---|---|
| [nvidia_gpu_exporter](https://github.com/utkuozdemir/nvidia_gpu_exporter) | `9835` | Per card: temperature, power, fan, memory, use and throttling |
| `prometheus-node-exporter`, from Ubuntu | `9100` | CPU temperature and use, memory, disk and network |

Install both on the AI server:

```bash
sudo apt install --no-install-recommends prometheus-node-exporter
cd "$(mktemp -d)"
base=https://github.com/utkuozdemir/nvidia_gpu_exporter/releases/download/v2.2.0
curl -fLO "$base/nvidia-gpu-exporter_2.2.0_linux_amd64.deb"
curl -fLO "$base/checksums.txt"
sha256sum --ignore-missing -c checksums.txt && sudo apt install ./nvidia-gpu-exporter_2.2.0_linux_amd64.deb
```

Neither has a password, so let only the host that runs Prometheus reach them:

```bash
sudo ufw allow from <PROMETHEUS_HOST> to any port 9100,9835 proto tcp
```

Then set `AI_SERVER_HOST` in OpenBao (`secret/infra`) to the AI server's LAN address and redeploy. Prometheus's targets page (`http://localhost:9090/targets`) should show `ai-server-node` and `ai-server-gpu` as up.

## Systems playground cost

The **Systems Playground Cost** dashboard turns power into ringgit for both machines: this host (a GMKtec NucBox K6) and the [AI server](#ai-server-hardware). It shows today, the last 7 days, any period you pick and each day, then splits the NucBox by app and the AI server by card.

Three boxes at the top set the assumptions. A change there lasts for that visit; to change a default, edit `systems-playground-cost.json`.

| Box | Default | What it is |
|---|---|---|
| Price per kWh (RM) | `0.4443` | TNB's domestic rate up to 1,500 kWh a month: energy 27.03 + capacity 4.55 + network 12.85 sen. Leaves out the RM10 retail charge, the monthly fuel adjustment (AFA), tax and rebates |
| AI server: rest of the PC (W) | `60` | Processor, board, fans and power supply losses |
| NucBox: rest of the PC (W) | `15` | Memory, SSD, fan and charger losses |

The two "rest" values are guesses; a smart plug with energy monitoring would give the real figures. **Measured** numbers use only the machines' own energy counters. **Whole PC (estimate)** adds the matching box for every minute the machine was on.

**Cost per app** splits the NucBox's whole cost by processor time: containers by Compose project, then the rest of WSL as *Ubuntu and Docker*, then everything else as *Windows and desktop apps* (`prometheus-rules.yml`). Idle power is shared out the same way, so on a quiet night the apps carry nearly all of it. The built-in graphics draw from the same meter but aren't counted as processor time.

The history comes from `prometheus-costs`, a second small Prometheus that copies about 70 series from the main one every minute (`prometheus-costs.yml`) and keeps them for 13 months, in roughly 120 MB. Keeping everything in the main Prometheus that long would take about 96 GB.

### NucBox power meter

WSL can't see the processor's power meter, so a small script reads it in Windows (`nucbox-power.ps1`). A scheduled task runs it once a minute and writes the energy and processor time to `C:\ProgramData\nucbox-power\nucbox.prom`, which `node-exporter` picks up through `/mnt/c`. Nothing listens on the network.

Install or update it from the repo's root. Windows asks for administrator rights, and the new window should end with `Installed and working`:

```powershell
Start-Process powershell -Verb RunAs -ArgumentList "-NoExit -ExecutionPolicy Bypass -File `"$PWD\self-host\infra\observability\nucbox-power.ps1`" -Install"
```

If the task stops, the NucBox's power goes blank on the dashboard instead of dropping to zero. A ready-made exporter such as windows_exporter won't run here: it is self-signed, and Smart App Control blocks it.

## Phase 2

Tempo is now live — the portfolio backend and frontend are instrumented with OpenTelemetry and export traces to it over OTLP gRPC (`localhost:4317`). No dashboard-building was done as part of wiring it up; use Grafana's **Explore** tab with the Tempo datasource (search by `service.name = portfolio-backend` or `portfolio-frontend`), and use a trace's "Logs for this span" link to jump to the matching Loki log line via the `trace_id` field the backend now logs.

Promtail is deprecated upstream in favour of [Grafana Alloy](https://grafana.com/docs/alloy/). It still works, and replacing it is on the backlog.

Mimir (long-term metrics storage beyond Prometheus's local retention) stays deferred — nothing at this app's traffic scale needs more than Prometheus's local `PROMETHEUS_RETENTION` window.

## Deploy

Deployed automatically by [`.github/workflows/deploy-infra-observability.yml`](../../../.github/workflows/deploy-infra-observability.yml) whenever `self-host/infra/observability/**` changes on `main` — copies the whole directory (compose file, `loki-config.yaml`, `promtail-config.yaml`, `prometheus.yml`, `tempo.yaml`, `grafana/provisioning/`) to the host, then `docker compose up -d`. Also started on host boot: `self-host/infra/scripts/wsl-startup.sh` auto-discovers any `self-host/infra/*/docker-compose.yml`, so no separate registration step is needed there.

**Before first deploy:** set `GRAFANA_ADMIN_PASSWORD` in OpenBao (same mechanism as every other infra secret — see [ADR 007](../../../docs/adrs/007-openbao-instead-of-infisical.md)). Weekly rotation replaces it after that. No fallback default — the deploy fails loudly if it's missing, deliberately, same convention as `REGISTRY_HOST`/`REGISTRY_USERNAME`/`REGISTRY_PASSWORD`.
