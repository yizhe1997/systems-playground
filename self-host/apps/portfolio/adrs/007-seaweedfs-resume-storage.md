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
- **Layout**: same as under Filebrowser. Keys are `resumes/prod/<uuid>__<name>` and `resumes/dev/<uuid>__<name>`
  (`resumeFilesDir()`, driven by `APP_ENV`), and the API still returns paths as `/resumes/<env>/<file>`. The
  backend refuses to presign a key outside the current environment's folder, and checks the object exists
  before presigning (a presigned URL is minted without asking the store, so a deleted file would otherwise
  be emailed as a link that 404s).
- **Expiry**: 24 hours, as before. Signing itself is local; the only store call is the existence check.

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

## Migration (2026-12)

**No data is copied.** The owner chose to start with an empty `portfolio-files` bucket; the ~5 files under
`~/infra/filebrowser/data/files` are not needed. What that means at cut-over:

- **Resume links already emailed** point at `files.<HOST>/share/...` and are served by Filebrowser, not the
  bucket. They keep working while the Filebrowser container runs, and expire within 24 hours anyway.
- **The saved "active resume"** (site config) still names an old `/resumes/prod/...` file. The approve dialog
  preselects it; approving with it fails with "no longer in storage" instead of emailing a dead link. Upload the
  resume again in the admin UI and mark it active.
- **CMS content**: nothing in the code reads from Filebrowser (native posts are stored inline since before this
  change). Only a URL pasted by hand into a post's cover image or external markdown URL that points at
  `files.<HOST>` would break once Filebrowser stops; check for one before step 4.

Order:

1. **Merge.** The portfolio deploy switches the backend to the bucket. The Filebrowser container keeps running
   (deleting its workflow does not stop it).
2. **Upload** the resume(s) through the admin UI and mark the active one.
3. **Check** by approving a test request sent to one of the `ADMIN_EMAILS` addresses; the emailed link should open
   the PDF from `s3.<HOST>`.
4. **24 hours after the last approval sent by the old backend**, stop Filebrowser:
   `cd ~/infra/filebrowser && docker compose down`. The next `cloudflared-sync.sh` run drops its tunnel route.
5. **Clean up**: `rm -rf ~/infra/filebrowser` (otherwise `wsl-startup.sh` keeps starting it at boot) and
   `docker volume rm filebrowser_db_data filebrowser_config_data`; delete the `files.<HOST>` DNS record in
   Cloudflare (the sync script never deletes DNS); delete the Infisical secrets `FILEBROWSER_PUBLIC_URL`,
   `FILEBROWSER_ADMIN_USERNAME`, `FILEBROWSER_ADMIN_PASSWORD` and the repo variable `FILES_SUBDOMAIN` if set.
   Older backup runs still hold `bind_filebrowser_files.tar.gz` until retention prunes them.
