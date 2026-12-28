package orgrepo

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestClean(t *testing.T) {
	for _, c := range []struct{ in, provider, url, wantProvider string }{
		{"https://GitHub.com/acme/config.git", "", "https://github.com/acme/config", GitHub},
		{"https://git.example.org/a/b/config/", "", "https://git.example.org/a/b/config", GitLab},
		{"https://code.example.org/acme/config?x=1#y", GitHub, "https://code.example.org/acme/config", GitHub},
	} {
		got, err := Connection{URL: c.in, Provider: c.provider}.Clean()
		if err != nil || got.URL != c.url || got.Provider != c.wantProvider || got.Branch != "main" {
			t.Errorf("%s: %+v, %v", c.in, got, err)
		}
	}
	for name, c := range map[string]Connection{
		"no https":         {URL: "http://git.example.org/a/b"},
		"a credential":     {URL: "https://me:pw@git.example.org/a/b"},
		"only a host":      {URL: "https://git.example.org"},
		"only a group":     {URL: "https://git.example.org/a"},
		"a page of it":     {URL: "https://github.com/acme/config/tree/main"},
		"a page of GitLab": {URL: "https://git.example.org/a/b/-/tree/main"},
		"climbing":         {URL: "https://git.example.org/a/../b"},
		"provider":         {URL: "https://git.example.org/a/b", Provider: "svn"},
		"branch":           {URL: "https://git.example.org/a/b", Branch: "x?y"},
		"subdir":           {URL: "https://git.example.org/a/b", Subdir: "../x"},
	} {
		if got, err := c.Clean(); err == nil {
			t.Errorf("%s: accepted as %+v", name, got)
		}
	}
}

type entry struct {
	name, body string
	kind       byte
}

func archive(t *testing.T, list ...entry) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	for _, e := range list {
		h := &tar.Header{Name: e.name, Mode: 0o644, Typeflag: tar.TypeReg, Size: int64(len(e.body))}
		if e.kind != 0 {
			h.Typeflag, h.Linkname, h.Size = e.kind, e.body, 0
		}
		if err := tw.WriteHeader(h); err != nil {
			t.Fatal(err)
		}
		if e.kind == 0 {
			_, _ = tw.Write([]byte(e.body))
		}
	}
	tw.Close()
	gz.Close()
	return buf.Bytes()
}

func TestUnpack(t *testing.T) {
	raw := archive(t,
		entry{name: "acme-config-1/", kind: tar.TypeDir},
		entry{name: "acme-config-1/README.md", body: "outside"},
		entry{name: "acme-config-1/org/covey.yaml", body: "kind: x"},
		entry{name: "acme-config-1/org/agents/ada/SOUL.md", body: "# Ada"},
		entry{name: "acme-config-1/org/link", body: "/etc/passwd", kind: tar.TypeSymlink},
		entry{name: "acme-config-1/../../../escape", body: "no"},
	)
	dir := t.TempDir()
	if err := unpack(bytes.NewReader(raw), "org", dir); err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(filepath.Join(dir, "agents/ada/SOUL.md")); err != nil || string(b) != "# Ada" {
		t.Errorf("%q %v", b, err)
	}
	for _, not := range []string{"link", "README.md", "../escape"} {
		if _, err := os.Lstat(filepath.Join(dir, not)); err == nil {
			t.Errorf("%s was unpacked", not)
		}
	}
	if err := unpack(bytes.NewReader(raw), "nowhere", t.TempDir()); err == nil {
		t.Error("a directory that is not there was accepted")
	}
	if err := unpack(bytes.NewReader(raw), "", t.TempDir()); err == nil {
		t.Error("a path that leads out of the archive was accepted")
	}
	big := archive(t, entry{name: "x/big", body: strings.Repeat("a", maxFile+1)})
	if err := unpack(bytes.NewReader(big), "", t.TempDir()); err == nil {
		t.Error("a file over the limit was accepted")
	}
	if err := unpack(strings.NewReader("<html>"), "", t.TempDir()); err == nil {
		t.Error("something else than an archive was accepted")
	}
}

// The token goes to the repository's host and nowhere else.
func TestTheTokenStaysWithTheHost(t *testing.T) {
	const sha = "0123456789012345678901234567890123456789"
	var elsewhere string
	other := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		elsewhere = "asked, token " + r.Header.Get("Authorization")
		_, _ = w.Write(archive(t, entry{name: "c-1/covey.yaml", body: "x"}))
	}))
	defer other.Close()
	var asked []string
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked = append(asked, r.URL.EscapedPath()+" "+r.Header.Get("Authorization"))
		if strings.Contains(r.URL.Path, "/commits/") {
			_, _ = w.Write([]byte(`{"sha":"` + sha + `","commit":{"message":"One\n\nmore"}}`))
			return
		}
		// 127.0.0.1 and localhost are two hosts to net/http.
		http.Redirect(w, r, strings.Replace(other.URL, "127.0.0.1", "localhost", 1)+"/x", http.StatusFound)
	}))
	defer srv.Close()
	client := srv.Client()
	client.Transport.(*http.Transport).TLSClientConfig.InsecureSkipVerify = true // the test's own two servers
	c, err := Connection{URL: srv.URL + "/acme/config", Provider: GitHub, Branch: "feature/x"}.Clean()
	if err != nil {
		t.Fatal(err)
	}
	c = c.WithToken("t0ken")
	f := &Fetcher{HTTP: client}
	head, err := f.Head(context.Background(), c)
	if err != nil || head.ID != sha || head.Title != "One" {
		t.Fatalf("%+v %v", head, err)
	}
	if err := f.Download(context.Background(), c, sha, t.TempDir()); err != nil {
		t.Fatal(err)
	}
	if asked[0] != "/api/v3/repos/acme/config/commits/feature%2Fx Bearer t0ken" {
		t.Errorf("asked %q", asked)
	}
	if elsewhere != "asked, token " {
		t.Errorf("the other host was %q", elsewhere)
	}
	// Without a client of its own it does not reach this machine.
	if _, err := (&Fetcher{}).Head(context.Background(), c); err == nil || !strings.Contains(err.Error(), "refused") {
		t.Errorf("reached the host itself: %v", err)
	}
}
