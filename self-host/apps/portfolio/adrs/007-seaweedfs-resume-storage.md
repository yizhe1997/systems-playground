# ADR 007: Resume files in the SeaweedFS bucket, links as presigned URLs

Supersedes [ADR 003](./003-secure-resume-storage.md). Date: 2026-12-19.

## Context

ADR 003 kept the resume PDFs out of Git by storing them in a shared Filebrowser container, and used Filebrowser's
share API for the 24-hour links emailed to approved requesters. Since then the platform gained SeaweedFS
(`self-host/infra/seaweedfs/`), an S3-compatible store introduced as Filebrowser's replacement, already used by
Tradecraft for its images. Keeping Filebrowser meant two file stores to run, update and back up, a second public
hostname (`files.<HOST>`), an admin username/password the backend logged in with on every call, and a SQLite
database on a WSL2 bind mount that had already caused one restart-loop incident.

## Decision

The portfolio backend stores resume files in its own SeaweedFS bucket, `portfolio-files`, over the S3 API, and the
emailed links are **S3 presigned GET URLs** valid for 24 hours.

- **Client**: `minio-go`, the client Tradecraft already uses (`backend/resume_files.go`). Path-style addressing,
  region `us-east-1`. The bucket is created on the first upload.
- **Endpoint**: `S3_ENDPOINT` is the public address `https://s3.<HOST>` (Cloudflare tunnel). A presigned URL is
  signed for the host it names, so the backend has to use the address the recipient's browser will open, not a
  Docker-internal one.
- **Credentials**: `S3_ACCESS_KEY`/`S3_SECRET_KEY`, mapped by `deploy-app-portfolio.yml` from the shared
  `SEAWEEDFS_S3_*` secrets in Infisical, or from `PORTFOLIO_S3_*` if set (same pattern as Tradecraft).
- **Layout**: unchanged from Filebrowser. Keys are `resumes/prod/<uuid>__<name>` and `resumes/dev/<uuid>__<name>`
  (`resumeFilesDir()`, driven by `APP_ENV`), and the API still returns paths as `/resumes/<env>/<file>`, so an
  "active resume" picked before the move keeps pointing at the same file. The backend refuses to presign a key
  outside the current environment's folder.
- **Expiry**: 24 hours, as before. Signing is local (no call to the store).

## Consequences

### Positive
- One file store for the platform; Filebrowser's container, deploy workflow, admin login and `files.<HOST>` route
  go away.
- No login round trip per request; no share records stored server-side.
- The bucket is a named Docker volume (`seaweedfs_data`), which `self-host/infra/scripts/wsl-backup.sh` already
  picks up in its volume step, instead of a bind-mounted folder with its own backup entry.

### Negative
- **No per-link revocation.** Filebrowser could delete a single share. A presigned link can only be killed early by
  deleting (or re-uploading under a new name) the file, or by rotating the access key, which kills every
  outstanding link and needs a redeploy of SeaweedFS, Tradecraft and the portfolio. Acceptable for a 24-hour link to
  a resume.
- **Links carry the access key id** (never the secret) in the query string, as every presigned URL does.
- The backend depends on the tunnel and SeaweedFS being up to list, upload or approve with a link; the rest of the
  site works without them (the routes answer 502 with a clear message).
- The backup is a live tarball of the SeaweedFS volume, not a quiesced snapshot.

## Migration (one-off, 2026-12)

The live host had about 5 files (~500 KB) under `~/infra/filebrowser/data/files`. Order, so no link ever breaks:

1. **Before merging**, copy the files into the bucket, keeping their paths. Run on the host (secrets from Infisical;
   `seaweedfs_default` is the SeaweedFS stack's Compose network, so this needs no published port):

   ```bash
   infisical run --env=prod -- sh -c 'docker run --rm --network seaweedfs_default \
     -v "$HOME/infra/filebrowser/data/files:/src:ro" rclone/rclone copy /src :s3:portfolio-files \
     --s3-provider=SeaweedFS --s3-endpoint=http://seaweedfs:8333 --s3-region=us-east-1 \
     --s3-access-key-id="$SEAWEEDFS_S3_ACCESS_KEY" --s3-secret-access-key="$SEAWEEDFS_S3_SECRET_KEY" -v'
   ```

   Re-running it is safe (it only copies what is missing or changed): run it again right before merging if a
   resume was uploaded in between. Check with the same command, `copy /src ...` replaced by `ls :s3:portfolio-files`.
2. **Merge.** The portfolio deploy switches the backend to the bucket. The Filebrowser container keeps running
   (deleting its workflow does not stop it), so links already emailed keep working.
3. **Check** the admin resume list shows the files, and approve a test request to one of the `ADMIN_EMAILS`
   addresses; the emailed link should open the PDF from `s3.<HOST>`.
4. **24 hours after the last approval sent by the old backend**, stop Filebrowser:
   `cd ~/infra/filebrowser && docker compose down`. The next `cloudflared-sync.sh` run drops its tunnel route.
5. **Clean up** when satisfied: `rm -rf ~/infra/filebrowser` (otherwise `wsl-startup.sh` keeps starting it at boot)
   and `docker volume rm filebrowser_db_data filebrowser_config_data`; delete the `files.<HOST>` DNS record in
   Cloudflare (the sync script never deletes DNS); delete the Infisical secrets `FILEBROWSER_PUBLIC_URL`,
   `FILEBROWSER_ADMIN_USERNAME`, `FILEBROWSER_ADMIN_PASSWORD` and the repo variable `FILES_SUBDOMAIN` if set.
   Older backup runs still hold `bind_filebrowser_files.tar.gz` until retention prunes them.

Files copied this way were uploaded before the backend set `Content-Disposition`, so they download under their
stored `<uuid>__<name>` name; re-upload one through the admin UI to get the clean name.
