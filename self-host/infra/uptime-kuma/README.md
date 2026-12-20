# uptime-kuma

[Uptime Kuma](https://github.com/louislam/uptime-kuma) (pinned): uptime checks and a public status page.

- **Address:** `https://kuma.<HOST>` (`KUMA_SUBDOMAIN` to change it) through the Cloudflare tunnel, and `http://localhost:3001` on the host. It is public on purpose, for the status page, and is protected by its own login ([ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md)).
- **Config:** monitors, notifications and status pages are set in its web UI and kept in its database, not in this repo.
- **Data:** the named volume `uptime_kuma_data` (SQLite), included in the nightly infra backup. Restore it like any other volume ([scripts README](../scripts/README.md#restoring-a-docker-volume)).
- **Secrets:** none. The deploy writes only `HOST` (and `KUMA_SUBDOMAIN` when set) to `.env`, so the boot script can render the tunnel label.

Deployed by `deploy-infra-uptime-kuma.yml` when this folder changes.
