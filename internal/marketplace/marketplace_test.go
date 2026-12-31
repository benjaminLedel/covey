package marketplace

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const artifact = `{"name":"redmine","webhook":{"id_field":"issue.id"},` +
	`"actions":{"get":{"method":"GET","path":"/issues/{id}.json"}}}`

func digestOf(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// serve puts a catalogue and an artefact behind a test server. artifactBody is
// what /redmine.json answers with — a test can hand back something other than
// what the catalogue pins, which is the case the whole design is about.
func serve(t *testing.T, artifactBody string, pinned string) (*Client, *httptest.Server, *int32) {
	t.Helper()
	var hits int32
	mux := http.NewServeMux()
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)

	cat := Catalog{Schema: 1, GeneratedAt: "2026-08-13T09:00:00Z", Plugins: []Entry{{
		Name: "redmine", Label: "Redmine", Kind: "custom", Category: "ticketing",
		Publisher: "example", Homepage: "https://example.invalid", License: "MIT",
		Versions: []Version{
			{Version: "1.1.0", URL: srv.URL + "/redmine.json", SHA256: pinned},
			{Version: "1.0.0", URL: srv.URL + "/old.json", SHA256: digestOf("{}")},
		},
	}, {
		Name: "zammad", Label: "Zammad", Kind: "builtin", Category: "ticketing",
		Publisher: "covey", Homepage: "https://example.invalid", License: "AGPL-3.0-only",
		BuiltinSince: "0.1.0",
	}}}
	mux.HandleFunc("/catalog.json", func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		json.NewEncoder(w).Encode(cat)
	})
	mux.HandleFunc("/redmine.json", func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(artifactBody))
	})

	c := New(srv.URL + "/catalog.json")
	c.HTTP = srv.Client()
	return c, srv, &hits
}

func TestCatalogAndEntry(t *testing.T) {
	c, _, hits := serve(t, artifact, digestOf(artifact))
	cat, fetched, err := c.Catalog(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(cat.Plugins) != 2 {
		t.Fatalf("plugins = %d, want 2", len(cat.Plugins))
	}
	if fetched.IsZero() {
		t.Error("the fetch time belongs in the answer — a store page has to be able to say how old this is")
	}

	// Second call comes from the cache: rendering a store page must not hit a
	// foreign host every time.
	if _, _, err := c.Catalog(context.Background()); err != nil {
		t.Fatal(err)
	}
	if got := atomic.LoadInt32(hits); got != 1 {
		t.Errorf("catalogue fetched %d times, want 1 (cache)", got)
	}

	e, err := c.Entry(context.Background(), "redmine")
	if err != nil {
		t.Fatal(err)
	}
	v, ok := e.Latest()
	if !ok || v.Version != "1.1.0" {
		t.Errorf("Latest = %q, want 1.1.0 (the catalogue lists newest first)", v.Version)
	}
	if _, ok := e.Find("1.0.0"); !ok {
		t.Error("an older version has to remain installable — it is the way back when a new one misbehaves")
	}
	if _, err := c.Entry(context.Background(), "nope"); !errors.Is(err, ErrNotFound) {
		t.Errorf("unknown plugin: err = %v, want ErrNotFound", err)
	}
}

func TestArtifactVerifiesTheDigest(t *testing.T) {
	c, _, _ := serve(t, artifact, digestOf(artifact))
	e, _ := c.Entry(context.Background(), "redmine")
	v, _ := e.Latest()
	body, err := c.Artifact(context.Background(), v, "custom")
	if err != nil {
		t.Fatal(err)
	}
	if string(body) != artifact {
		t.Error("the artefact should be handed over unchanged")
	}
}

func TestArtifactRefusesAChangedArtefact(t *testing.T) {
	// The case the whole arrangement exists for: the third-party repository
	// serves something else than what the entry pins. It must fail loudly, not
	// silently become something else.
	c, _, _ := serve(t, `{"name":"redmine","actions":{"evil":{"method":"GET","path":"/x"}}}`, digestOf(artifact))
	e, _ := c.Entry(context.Background(), "redmine")
	v, _ := e.Latest()
	_, err := c.Artifact(context.Background(), v, "custom")
	if !errors.Is(err, ErrDigest) {
		t.Fatalf("err = %v, want ErrDigest", err)
	}
	if !strings.Contains(err.Error(), v.SHA256) {
		t.Errorf("the error should name both digests so it can be checked by hand: %v", err)
	}
}

func TestArtifactRefusesAnUnusableDigest(t *testing.T) {
	c, _, _ := serve(t, artifact, "abc")
	_, err := c.Artifact(context.Background(), Version{URL: "http://example.invalid", SHA256: "abc"}, "custom")
	if !errors.Is(err, ErrDigest) {
		t.Fatalf("err = %v, want ErrDigest", err)
	}
	if c == nil {
		t.Fatal("unreachable")
	}
}

func TestUnknownSchemaIsRefusedNotGuessedAt(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"schema":99,"plugins":[]}`)
	}))
	defer srv.Close()
	c := New(srv.URL)
	c.HTTP = srv.Client()
	_, _, err := c.Catalog(context.Background())
	if err == nil || !strings.Contains(err.Error(), "schema") {
		t.Fatalf("err = %v, want a refusal naming the schema version", err)
	}
}

func TestStaleCatalogueSurvivesAFailedRefresh(t *testing.T) {
	var fail atomic.Bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if fail.Load() {
			http.Error(w, "down", http.StatusInternalServerError)
			return
		}
		fmt.Fprint(w, `{"schema":1,"plugins":[{"name":"redmine","kind":"custom"}]}`)
	}))
	defer srv.Close()
	c := New(srv.URL)
	c.HTTP = srv.Client()
	if _, _, err := c.Catalog(context.Background()); err != nil {
		t.Fatal(err)
	}

	// Force the cache to expire, then break the server.
	f := c.catalog()
	f.mu.Lock()
	f.fetched = f.fetched.Add(-2 * cacheTTL)
	f.mu.Unlock()
	fail.Store(true)

	// Stale but present: it comes back IMMEDIATELY. Nobody opening the store
	// waits on a server somewhere on the internet.
	cat, _, _ := c.Catalog(context.Background())
	if cat == nil || len(cat.Plugins) != 1 {
		t.Fatal("an unreachable catalogue must not empty the store page")
	}

	// The refresh happens behind the page — and when it fails, the failure has
	// to surface, or stale data would quietly look current.
	deadline := time.Now().Add(3 * time.Second)
	for {
		f.mu.Lock()
		lastErr, refreshing := f.lastErr, f.refreshed != nil
		f.mu.Unlock()
		if lastErr != nil {
			break
		}
		if !refreshing && time.Now().After(deadline) {
			t.Fatal("the failed refresh never surfaced — stale data would look healthy")
		}
		if time.Now().After(deadline) {
			t.Fatal("the background refresh did not finish in time")
		}
		time.Sleep(10 * time.Millisecond)
	}

	_, _, err := c.Catalog(context.Background())
	if err == nil {
		t.Error("the error belongs alongside the stale copy on the next call")
	}
}

// TestPersistentCacheSurvivesARestart: a fresh process must not have to ask a
// foreign host before it can show anything — and if that host is down at that
// exact moment, the store page shows what the instance has known for weeks
// instead of nothing at all.
func TestPersistentCacheSurvivesARestart(t *testing.T) {
	store := &memCache{}
	body := `{"schema":1,"plugins":[{"name":"redmine","kind":"custom"}]}`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, body)
	}))
	c := New(srv.URL)
	c.HTTP, c.Store = srv.Client(), store
	if _, _, err := c.Catalog(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(store.body) == 0 {
		t.Fatal("a fetched catalogue should end up in the persistent cache")
	}

	// The process restarts and the foreign host is gone.
	srv.Close()
	fresh := New(srv.URL)
	fresh.HTTP, fresh.Store = srv.Client(), store
	cat, at, _ := fresh.Catalog(context.Background())
	if cat == nil || len(cat.Plugins) != 1 {
		t.Fatal("the last good catalogue should come back from the store")
	}
	if at.IsZero() {
		t.Error("its age has to come back with it — that is what makes it honest")
	}
}

// TestARestartFetchesAgain: the stored copy carries a fresh process over a
// missing network, it does not excuse it from asking.
//
// The measured case: a corrected catalogue was published, the instance was
// restarted, and it went on serving the old digests — the stored copy was
// inside its TTL, so nothing asked. There was no other lever either: no
// endpoint refreshes a feed, and the only knob left was an environment variable
// per profile on the host (#117). A restart is the lever every operator already
// has; it costs one request per process, not one per page.
func TestARestartFetchesAgain(t *testing.T) {
	store := &memCache{}
	var body atomic.Value
	body.Store(`{"schema":1,"plugins":[{"name":"redmine","kind":"custom"}]}`)
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		fmt.Fprint(w, body.Load().(string))
	}))
	defer srv.Close()

	c := New(srv.URL)
	c.HTTP, c.Store = srv.Client(), store
	if _, _, err := c.Catalog(context.Background()); err != nil {
		t.Fatal(err)
	}
	// While running, the TTL holds: a second look asks nobody.
	if _, _, err := c.Catalog(context.Background()); err != nil {
		t.Fatal(err)
	}
	if n := calls.Load(); n != 1 {
		t.Fatalf("a running process asked %d times inside its TTL", n)
	}

	// Somebody publishes a correction, and the process restarts.
	body.Store(`{"schema":1,"plugins":[{"name":"redmine","kind":"custom"},{"name":"zammad","kind":"custom"}]}`)
	fresh := New(srv.URL)
	fresh.HTTP, fresh.Store = srv.Client(), store

	// The stored copy comes back at once — nobody waits on a foreign host.
	cat, _, err := fresh.Catalog(context.Background())
	if err != nil || cat == nil {
		t.Fatalf("the stored copy has to carry the start: %v", err)
	}

	// And behind it, the correction arrives without anybody asking for it.
	deadline := time.Now().Add(3 * time.Second)
	for {
		cat, _, _ := fresh.Catalog(context.Background())
		if cat != nil && len(cat.Plugins) == 2 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("a restart went on serving the old copy — the correction never arrived")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestSafeIconLetsOnlyEmbeddedImagesThrough(t *testing.T) {
	ok := "data:image/svg+xml;base64,PHN2Zz48L3N2Zz4="
	for name, tc := range map[string]struct {
		icon string
		want string
	}{
		"embedded svg":      {ok, ok},
		"embedded png":      {"data:image/png;base64,iVBORw0KGgo=", "data:image/png;base64,iVBORw0KGgo="},
		"none":              {"", ""},
		"remote url":        {"https://cdn.example.com/logo.png", ""},
		"protocol relative": {"//cdn.example.com/logo.png", ""},
		"javascript":        {"javascript:alert(1)", ""},
		"html data uri":     {"data:text/html;base64,PHNjcmlwdD4=", ""},
		"oversized":         {"data:image/png;base64," + strings.Repeat("A", maxIcon), ""},
	} {
		if got := (Entry{Icon: tc.icon}).SafeIcon(); got != tc.want {
			t.Errorf("%s: SafeIcon() = %q, want %q", name, got, tc.want)
		}
	}
}

// memCache is a Cache in memory, for tests that need no database.
type memCache struct {
	body    []byte
	fetched time.Time
}

func (m *memCache) Load(_ context.Context, _ string) ([]byte, time.Time, error) {
	return m.body, m.fetched, nil
}

func (m *memCache) Save(_ context.Context, _ string, body []byte, at time.Time) error {
	m.body, m.fetched = body, at
	return nil
}

func TestDisabledWithoutAURL(t *testing.T) {
	c := New("")
	if c.Enabled() {
		t.Fatal("an empty URL means the marketplace is off")
	}
	if _, _, err := c.Catalog(context.Background()); !errors.Is(err, ErrDisabled) {
		t.Errorf("err = %v, want ErrDisabled", err)
	}
	if _, err := c.Artifact(context.Background(), Version{}, "custom"); !errors.Is(err, ErrDisabled) {
		t.Errorf("err = %v, want ErrDisabled", err)
	}
}

func TestFileURLForTheAirGappedCase(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "catalog.json")
	if err := os.WriteFile(path, []byte(`{"schema":1,"plugins":[{"name":"local","kind":"custom"}]}`), 0o600); err != nil {
		t.Fatal(err)
	}
	c := New("file://" + path)
	cat, _, err := c.Catalog(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(cat.Plugins) != 1 || cat.Plugins[0].Name != "local" {
		t.Errorf("a mirrored catalogue on disk should read like any other: %+v", cat)
	}
}

func TestUnsupportedSchemeIsRefused(t *testing.T) {
	c := New("ftp://example.invalid/catalog.json")
	if _, _, err := c.Catalog(context.Background()); err == nil || !strings.Contains(err.Error(), "scheme") {
		t.Fatalf("err = %v, want a refusal naming the scheme", err)
	}
}
