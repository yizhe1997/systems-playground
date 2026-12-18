package main

import (
	"context"
	"fmt"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/gofiber/fiber/v2"
	"github.com/google/uuid"
	"github.com/minio/minio-go/v7"
	"github.com/minio/minio-go/v7/pkg/credentials"
)

// shareLinkExpiry is how long a resume link emailed to a requester works.
const shareLinkExpiry = 24 * time.Hour

// s3CallTimeout bounds every call to the bucket, so a hung store fails the
// admin request instead of holding it open.
const s3CallTimeout = 30 * time.Second

// appEnv reports the deployment environment ("development" or "production"),
// driven by APP_ENV (set explicitly per docker-compose.override.yml /
// docker-compose.prod.yml - see resumeFilesDir). Defaults to "development"
// when unset: a binary run outside either compose file (a bare `go run`, a
// misconfigured deploy) is far more likely to be a local/test run than a
// real production deploy, and a real prod deploy always sets this
// explicitly - see docker-compose.prod.yml.
func appEnv() string {
	if v := os.Getenv("APP_ENV"); v != "" {
		return v
	}
	return "development"
}

// resumeFilesDir is the key prefix uploaded resume/CV files live under in the
// bucket, split per environment so local/dev test uploads never land next to
// real production resume attachments - dev and prod point at the same
// SeaweedFS bucket (same S3_ENDPOINT/S3_BUCKET), so without this split they'd
// share one folder. Kept in the leading-slash form the Filebrowser era used
// (ResumeFile.Path, and any "active resume" an admin picked, look like
// "/resumes/prod/<uuid>__cv.pdf"), so the frontend needed no change; see
// resumeObjectKey for the bucket key.
func resumeFilesDir() string {
	if appEnv() == "production" {
		return "/resumes/prod"
	}
	return "/resumes/dev"
}

// resumeObjectKey turns a resume path ("/resumes/prod/<file>") into its
// bucket key ("resumes/prod/<file>"), refusing anything outside this
// environment's resumeFilesDir - the path comes from the admin UI, and a
// presigned link must never be minted for some other object in the bucket.
func resumeObjectKey(path string) (string, error) {
	key := strings.TrimPrefix(path, "/")
	prefix := strings.TrimPrefix(resumeFilesDir(), "/") + "/"
	name := strings.TrimPrefix(key, prefix)
	if !strings.HasPrefix(key, prefix) || name == "" || strings.Contains(name, "/") || name == ".." {
		return "", fmt.Errorf("%q is not a resume file in %s", path, resumeFilesDir())
	}
	return key, nil
}

// resumeStore is the S3 bucket (SeaweedFS, self-host/infra/seaweedfs) the
// resume files live in. Same client and settings as tradecraft's
// internal/objects: minio-go, path-style, region us-east-1.
type resumeStore struct {
	c      *minio.Client
	bucket string

	mu      sync.Mutex
	checked bool // the bucket is known to exist
}

var (
	storeOnce sync.Once
	storeInst *resumeStore
	storeErr  error
)

// getResumeStore builds the store once from S3_ENDPOINT (the public address,
// e.g. https://s3.example.com - presigned links are signed for this host, so
// it must be one a recipient's browser can reach), S3_ACCESS_KEY,
// S3_SECRET_KEY, S3_BUCKET (default portfolio-files) and S3_REGION (default
// us-east-1).
func getResumeStore() (*resumeStore, error) {
	storeOnce.Do(func() { storeInst, storeErr = newResumeStore() })
	return storeInst, storeErr
}

func newResumeStore() (*resumeStore, error) {
	endpoint := strings.TrimSpace(os.Getenv("S3_ENDPOINT"))
	u, err := url.Parse(endpoint)
	if endpoint == "" || err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
		return nil, fmt.Errorf("S3_ENDPOINT must be an address like https://s3.example.com")
	}
	key, secret := os.Getenv("S3_ACCESS_KEY"), os.Getenv("S3_SECRET_KEY")
	if key == "" || secret == "" {
		return nil, fmt.Errorf("S3_ACCESS_KEY and S3_SECRET_KEY must be set")
	}
	bucket := os.Getenv("S3_BUCKET")
	if bucket == "" {
		bucket = "portfolio-files"
	}
	region := os.Getenv("S3_REGION")
	if region == "" {
		region = "us-east-1"
	}
	c, err := minio.New(u.Host, &minio.Options{
		Creds:        credentials.NewStaticV4(key, secret, ""),
		Secure:       u.Scheme == "https",
		Region:       region, // set, so presigning never asks the server for the bucket's location
		BucketLookup: minio.BucketLookupPath,
	})
	if err != nil {
		return nil, err
	}
	return &resumeStore{c: c, bucket: bucket}, nil
}

// ensure creates the bucket the first time an upload needs it, so a fresh
// SeaweedFS needs no setup step.
func (s *resumeStore) ensure(ctx context.Context) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.checked {
		return nil
	}
	ok, err := s.c.BucketExists(ctx, s.bucket)
	if err != nil {
		return err
	}
	if !ok {
		if err := s.c.MakeBucket(ctx, s.bucket, minio.MakeBucketOptions{}); err != nil {
			if again, e2 := s.c.BucketExists(ctx, s.bucket); e2 != nil || !again {
				return err
			}
		}
	}
	s.checked = true
	return nil
}

// shareLink presigns a GET for one resume, valid for shareLinkExpiry. Signing
// is local (no call to the store), so the link works as long as the object
// and the key pair do - revoking the key kills every outstanding link.
func (s *resumeStore) shareLink(ctx context.Context, path string) (string, error) {
	key, err := resumeObjectKey(path)
	if err != nil {
		return "", err
	}
	// Presigning never checks the object exists, and the approve dialog
	// preselects the saved "active resume" path, which can outlive its file
	// (deleted, or from before the move off Filebrowser). Without this check
	// the requester would be emailed a link that 404s.
	statCtx, cancel := context.WithTimeout(ctx, s3CallTimeout)
	defer cancel()
	if _, err := s.c.StatObject(statCtx, s.bucket, key, minio.StatObjectOptions{}); err != nil {
		if minio.ToErrorResponse(err).StatusCode == http.StatusNotFound {
			return "", fmt.Errorf("the file is no longer in storage - pick another resume")
		}
		return "", err
	}
	u, err := s.c.PresignedGetObject(ctx, s.bucket, key, shareLinkExpiry, nil)
	if err != nil {
		return "", err
	}
	return u.String(), nil
}

type ResumeFile struct {
	Name     string `json:"name"`     // display name (original filename, as uploaded)
	Filename string `json:"filename"` // unique stored filename under resumeFilesDir - what delete targets
	Path     string `json:"path"`     // "/resumes/<env>/<filename>" - what "active resume" tracks
	Size     int64  `json:"size"`
	Modified string `json:"modified"`
}

// storedFilenameToDisplayName recovers the original filename from a
// uuid__original.ext stored name (see the upload handler). Falls back to the
// raw stored name for anything without that separator, so a file that
// somehow predates this scheme still lists instead of erroring.
func storedFilenameToDisplayName(stored string) string {
	parts := strings.SplitN(stored, "__", 2)
	if len(parts) == 2 {
		return parts[1]
	}
	return stored
}

// storageUnavailableError is returned (as a JSON body, not a panic) any time
// the object store can't be reached or rejects the request - misconfiguration
// or an unreachable SeaweedFS is expected here (it's a separate infra
// service), so callers get a clear message instead of a raw 500.
func storageUnavailableError(c *fiber.Ctx, err error) error {
	return c.Status(fiber.StatusBadGateway).JSON(fiber.Map{
		"error": fmt.Sprintf("Resume file storage is unreachable or misconfigured (check S3_ENDPOINT, S3_ACCESS_KEY, S3_SECRET_KEY, S3_BUCKET): %v", err),
	})
}

// RegisterResumeFileRoutes exposes the admin resume/CV upload widget's
// backend - list/upload/delete under resumeFilesDir in the bucket, all behind
// authMiddleware. The 24h links emailed on approval are presigned GETs from
// the same store (resumeStore.shareLink, called from resume.go).
func RegisterResumeFileRoutes(app *fiber.App) {
	admin := app.Group("/admin/resume-files", authMiddleware)

	admin.Get("/", func(c *fiber.Ctx) error {
		s, err := getResumeStore()
		if err != nil {
			return storageUnavailableError(c, err)
		}
		ctx, cancel := context.WithTimeout(c.Context(), s3CallTimeout)
		defer cancel()

		prefix := strings.TrimPrefix(resumeFilesDir(), "/") + "/"
		files := make([]ResumeFile, 0)
		for obj := range s.c.ListObjects(ctx, s.bucket, minio.ListObjectsOptions{Prefix: prefix}) {
			if obj.Err != nil {
				// No bucket yet (nothing uploaded) is an empty list, not an error.
				if minio.ToErrorResponse(obj.Err).Code == "NoSuchBucket" {
					return c.JSON([]ResumeFile{})
				}
				return storageUnavailableError(c, obj.Err)
			}
			name := strings.TrimPrefix(obj.Key, prefix)
			if name == "" || strings.HasSuffix(obj.Key, "/") {
				continue // a "directory" marker
			}
			files = append(files, ResumeFile{
				Name:     storedFilenameToDisplayName(name),
				Filename: name,
				Path:     "/" + obj.Key,
				Size:     obj.Size,
				Modified: obj.LastModified.UTC().Format(time.RFC3339),
			})
		}
		return c.JSON(files)
	})

	admin.Post("/", func(c *fiber.Ctx) error {
		fileHeader, err := c.FormFile("file")
		if err != nil {
			return c.Status(fiber.StatusBadRequest).JSON(fiber.Map{"error": "No file provided."})
		}

		f, err := fileHeader.Open()
		if err != nil {
			return c.Status(fiber.StatusInternalServerError).JSON(fiber.Map{"error": "Failed to read uploaded file."})
		}
		defer f.Close()

		s, err := getResumeStore()
		if err != nil {
			return storageUnavailableError(c, err)
		}
		ctx, cancel := context.WithTimeout(c.Context(), s3CallTimeout)
		defer cancel()
		if err := s.ensure(ctx); err != nil {
			return storageUnavailableError(c, err)
		}

		// filepath.Base strips any directory components from the
		// client-supplied filename - without it, a crafted filename like
		// "../../etc/whatever" would land outside resumeFilesDir.
		originalName := filepath.Base(fileHeader.Filename)
		// Prefixing with a UUID keeps the stored filename unique regardless of
		// what the admin names their files - uploading a second "resume.pdf"
		// adds a second file instead of overwriting the first.
		storedFilename := uuid.New().String() + "__" + originalName
		uploadPath := resumeFilesDir() + "/" + storedFilename

		contentType := fileHeader.Header.Get("Content-Type")
		if contentType == "" {
			contentType = "application/octet-stream"
		}
		_, err = s.c.PutObject(ctx, s.bucket, strings.TrimPrefix(uploadPath, "/"), f, fileHeader.Size, minio.PutObjectOptions{
			ContentType: contentType,
			// So the recipient's browser saves it under the name the admin
			// uploaded, not "<uuid>__name".
			ContentDisposition: mime.FormatMediaType("inline", map[string]string{"filename": originalName}),
		})
		if err != nil {
			return storageUnavailableError(c, err)
		}

		recordAudit(c.Context(), actorFromRequest(c), "resume_file.upload", "resume_file", storedFilename, originalName)

		return c.JSON(fiber.Map{"status": "success", "path": uploadPath, "name": originalName, "filename": storedFilename})
	})

	admin.Delete("/:filename", func(c *fiber.Ctx) error {
		// Fiber hands the param over still percent-encoded ("My%20CV.pdf"),
		// and an S3 delete of a key that doesn't exist succeeds silently.
		raw, err := url.PathUnescape(c.Params("filename"))
		filename := filepath.Base(raw)
		key, keyErr := resumeObjectKey(resumeFilesDir() + "/" + filename)
		if err != nil || keyErr != nil || filename == "." {
			return c.Status(fiber.StatusBadRequest).JSON(fiber.Map{"error": "No file specified."})
		}

		s, err := getResumeStore()
		if err != nil {
			return storageUnavailableError(c, err)
		}
		ctx, cancel := context.WithTimeout(c.Context(), s3CallTimeout)
		defer cancel()
		if err := s.c.RemoveObject(ctx, s.bucket, key, minio.RemoveObjectOptions{}); err != nil {
			return storageUnavailableError(c, err)
		}

		recordAudit(c.Context(), actorFromRequest(c), "resume_file.delete", "resume_file", filename, "")

		return c.JSON(fiber.Map{"status": "success"})
	})
}
