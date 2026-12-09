#!/bin/sh
# Prints a launch URL for the running dsh stack: the Tailscale one (https://dsh.<tailnet>.ts.net) when TS_TAILNET
# is set in .env, otherwise the loopback one. Pass "local" to force the loopback URL.
set -eu
cd "$(dirname "$0")"

url=$(docker compose logs --no-log-prefix dsh 2>&1 | grep -o 'http://127.0.0.1:3080/?token=[A-Za-z0-9_-]*' | tail -1 || true)
[ -n "$url" ] || { echo "no launch URL yet - is the stack up and healthy? (docker compose ps)" >&2; exit 1; }
token="${url#*token=}"

tailnet=""
if [ "${1:-}" != "local" ]; then
  tailnet=$(sed -n 's/^TS_TAILNET=//p' .env 2>/dev/null | tail -1 || true)
fi

if [ -n "$tailnet" ]; then
  echo "https://dsh.${tailnet}/?token=${token}"
else
  port=$(docker compose port gateway 3081 2>/dev/null | sed 's/.*://' || true)
  echo "http://127.0.0.1:${port:-3080}/?token=${token}"
fi
