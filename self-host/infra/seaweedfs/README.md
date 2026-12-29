# seaweedfs

Self-hosted S3-compatible object store, the platform's shared file store (it replaced Filebrowser). One
`weed mini` container: master, volume, filer, S3 gateway and admin UI in a single process. Chosen
over Garage for many-small-files workloads and the built-in UI.

- **S3 API** — `https://${S3_SUBDOMAIN:-s3}.${HOST}` via the Cloudflare tunnel. Path-style addressing, region `us-east-1`.
- **Admin UI** — `http://localhost:23646` on the host, and `https://s3-admin.<tailnet>.ts.net` from your other devices if you use Tailscale (the `ts-s3-admin` sidecar, [ADR 005](../../../docs/adrs/005-tailscale-for-owner-only-services.md)). Not on the public internet unless the repo variable `S3_ADMIN_PUBLIC=true`, which also publishes `https://s3-admin.<HOST>` through the tunnel. Login is user `admin` + the current `SEAWEEDFS_ADMIN_PASSWORD` in OpenBao, which changes every Sunday 03:00 UTC ([rotation](../openbao/README.md#rotation)); it has a Files page, so it doubles as the object browser.
- **Secrets** (OpenBao, `secret/infra`): `SEAWEEDFS_S3_ACCESS_KEY`, `SEAWEEDFS_S3_SECRET_KEY`, `SEAWEEDFS_ADMIN_PASSWORD`. Optional repo var `SEAWEEDFS_BUCKETS` (comma-separated, pre-created on start).
- **Data** — named volume `seaweedfs_data`, not plain files on the host. The nightly infra `wsl-backup.sh` tars it with the other infra volumes (a live copy, not quiesced).
- **Buckets in use** — `portfolio-files` (resume uploads; emailed links are 24h presigned URLs, [portfolio ADR 007](../../apps/portfolio/adrs/007-seaweedfs-resume-storage.md)) and `tradecraft-images`. Both are made on first use. Presigned links are signed for `s3.<HOST>`, so changing `S3_SUBDOMAIN` breaks links already sent.
- **Image** is pinned. Renovate opens a PR for a new version (never auto-merged); bump on purpose.
