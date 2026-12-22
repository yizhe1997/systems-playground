#!/bin/bash

# Load .env from the same directory as this script (~/infra/.env on the live host)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/.env" ]; then
  source <(tr -d '\r' < "$SCRIPT_DIR/.env")
fi

INFRA_LOG_DIR="$(printf '%s' "${INFRA_LOG_DIR:-$SCRIPT_DIR/logs}" | tr -d '\r')"
mkdir -p "$INFRA_LOG_DIR"
LOGFILE="$INFRA_LOG_DIR/wsl-startup.log"

# --- Log rotation (keep last 5) ---
for i in 4 3 2 1; do
  [ -f "$LOGFILE.$i" ] && mv "$LOGFILE.$i" "$LOGFILE.$((i+1))"
done
[ -f "$LOGFILE" ] && mv "$LOGFILE" "$LOGFILE.1"
touch "$LOGFILE"
chmod 664 "$LOGFILE"

exec > >(tee -a "$LOGFILE") 2>&1
echo "=== Startup $(date) ==="

# No manual Docker start here - this script now runs as the ExecStart of a systemd oneshot unit
# (self-host/infra/scripts/systemd/systems-playground-infra.service, installed by
# scripts/bootstrap.sh) ordered `After=docker.service`/`Requires=docker.service`, so systemd
# already guarantees dockerd is up before this script's first line runs.

# WSL gives eth0 the smallest MTU of any Windows adapter, which is 1280 once Tailscale is installed on
# Windows. The Tailscale sidecars' WireGuard packets (~80 bytes overhead) then no longer fit, and
# https://*.ts.net from this PC stalls in the TLS handshake (other devices are unaffected). The Windows
# side of the link is 1500, so restore that. ADR 005.
eth0_mtu=$(cat /sys/class/net/eth0/mtu 2>/dev/null || echo 1500)
if grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null && [ "$eth0_mtu" -lt 1500 ]; then
  ip link set eth0 mtu 1500 && echo "[*] eth0 MTU $eth0_mtu -> 1500 (Tailscale sidecars)" \
    || echo "[!] Could not raise eth0 MTU from $eth0_mtu; tailnet URLs may stall from this PC"
fi

# Auto-discover infra services: any subdirectory of SCRIPT_DIR with a docker-compose.yml
echo "[*] Discovering infra services in $SCRIPT_DIR..."
APPS=()
for compose_file in "$SCRIPT_DIR"/*/docker-compose.yml; do
  [ -f "$compose_file" ] && APPS+=("$(dirname "$compose_file")")
done

if [ ${#APPS[@]} -eq 0 ]; then
  echo "[!] No services found — nothing to start."
  exit 1
fi

# openbao-databases joins OpenBao to the Postgres containers whose passwords it rotates. No stack owns
# it (each `docker compose down` would delete it otherwise), so make sure it exists before any stack
# starts. Docker keeps it across reboots; this covers a new host.
docker network inspect openbao-databases >/dev/null 2>&1 || docker network create openbao-databases >/dev/null

# The self-hosted registry is a dependency of any service that pulls a prebuilt image from it
# instead of a public registry (n8n today, and any future built-and-pushed service) — it has to
# be up and reachable before those services' `docker compose pull` runs, not just started
# alongside them in whatever order the directory glob happens to return (alphabetically, "n8n"
# sorts before "registry", which is exactly backwards), so it is started first.
# Directory name overridable via env so a test fixture can never collide with the real
# ~/infra/registry: Compose infers a project's identity from directory basename alone.
REGISTRY_DIR="$SCRIPT_DIR/${REGISTRY_DIR_NAME:-registry}"
if [ -f "$REGISTRY_DIR/docker-compose.yml" ]; then
  echo "[*] Starting registry first (dependency for services that pull their image from here)..."
  cd "$REGISTRY_DIR" || { echo "[!] Could not cd into $REGISTRY_DIR"; exit 1; }
  docker compose pull
  docker compose up -d

  echo "[*] Waiting for registry to accept connections..."
  REGISTRY_READY=false
  for i in $(seq 1 30); do
    # No -f: registry requires auth on /v2/ (REGISTRY_AUTH=htpasswd), so a 401 is still a sign
    # of life. Only a real connection failure (refused/timeout) should count as "not ready yet".
    if curl -s -o /dev/null "http://localhost:5000/v2/"; then
      echo "[✔] registry is reachable (after ${i}0s)."
      REGISTRY_READY=true
      break
    fi
    sleep 10
  done
  if [ "$REGISTRY_READY" != true ]; then
    echo "[!] registry did not become reachable after 5 minutes. Continuing anyway — services"
    echo "    that pull their image from here may fail to start."
  fi
  cd "$SCRIPT_DIR" || exit 1
fi

echo "[*] Starting remaining docker compose services..."
for APP_DIR in "${APPS[@]}"; do
  [ "$APP_DIR" = "$REGISTRY_DIR" ] && continue
  echo "    -> Starting $APP_DIR"
  cd "$APP_DIR" || continue
  docker compose pull
  docker compose up -d
done

# Cloudflare tunnel + cloudflared-sync are no longer started here - they run as their own
# `Restart=always` systemd user units (self-host/infra/scripts/systemd/cloudflared.service and
# cloudflared-sync.service, installed by scripts/bootstrap.sh), independent of this script's own
# lifecycle. That gets them real crash recovery (a dead tunnel process comes back on its own
# instead of staying down until the next full host reboot, which is what actually happened once)
# instead of the one-shot `nohup ... &` this script used to do.

echo "[*] Startup complete."
