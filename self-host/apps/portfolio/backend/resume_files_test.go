package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

func TestResumeFilesDir(t *testing.T) {
	cases := []struct {
		name    string
		appEnv  string
		wantDir string
	}{
		{"unset defaults to dev", "", "/resumes/dev"},
		{"development is explicit dev", "development", "/resumes/dev"},
		{"production", "production", "/resumes/prod"},
		{"unrecognized value falls back to dev", "staging", "/resumes/dev"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("APP_ENV", tc.appEnv)
			if got := resumeFilesDir(); got != tc.wantDir {
				t.Errorf("resumeFilesDir() with APP_ENV=%q = %q, want %q", tc.appEnv, got, tc.wantDir)
			}
		})
	}
}

func TestResumeObjectKey(t *testing.T) {
	t.Setenv("APP_ENV", "production")
	cases := []struct {
		path, want string
		ok         bool
	}{
		{"/resumes/prod/abc__cv.pdf", "resumes/prod/abc__cv.pdf", true},
		{"resumes/prod/abc__cv.pdf", "resumes/prod/abc__cv.pdf", true},
		{"/resumes/dev/abc__cv.pdf", "", false}, // other environment
		{"/resumes/prod/", "", false},
		{"/resumes/prod/../secret", "", false},
		{"/resumes/prod/sub/x.pdf", "", false},
		{"/other/x.pdf", "", false},
	}
	for _, tc := range cases {
		got, err := resumeObjectKey(tc.path)
		if (err == nil) != tc.ok || got != tc.want {
			t.Errorf("resumeObjectKey(%q) = %q, %v; want %q, ok=%v", tc.path, got, err, tc.want, tc.ok)
		}
	}
}

// The link must point at S3_ENDPOINT, path-style, and expire after 24h; a
// missing object must fail instead of emailing a link that 404s. A stub
// answers the HEAD (StatObject) call - signing itself is local.
func TestShareLink(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodHead && r.URL.Path == "/portfolio-files/resumes/prod/abc__cv.pdf" {
			w.Header().Set("Last-Modified", time.Now().UTC().Format(http.TimeFormat))
			w.Header().Set("ETag", `"x"`)
			w.Header().Set("Content-Length", "1")
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer srv.Close()
	t.Setenv("APP_ENV", "production")
	t.Setenv("S3_ENDPOINT", srv.URL)
	t.Setenv("S3_ACCESS_KEY", "k")
	t.Setenv("S3_SECRET_KEY", "s")
	s, err := newResumeStore()
	if err != nil {
		t.Fatal(err)
	}
	link, err := s.shareLink(context.Background(), "/resumes/prod/abc__cv.pdf")
	if err != nil {
		t.Fatal(err)
	}
	u, _ := url.Parse(link)
	want, _ := url.Parse(srv.URL)
	if u.Host != want.Host || u.Path != "/portfolio-files/resumes/prod/abc__cv.pdf" || u.Query().Get("X-Amz-Expires") != "86400" {
		t.Errorf("unexpected link %s", link)
	}
	if _, err := s.shareLink(context.Background(), "/resumes/prod/gone__cv.pdf"); err == nil {
		t.Error("presigned a link to an object that does not exist")
	}
	if _, err := s.shareLink(context.Background(), "/resumes/dev/abc__cv.pdf"); err == nil {
		t.Error("presigned a key outside this environment's folder")
	}
}
