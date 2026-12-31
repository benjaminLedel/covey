package runner

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"covey/internal/engines"
)

// A host says which engines it cannot provide, instead of looking ready while
// every task of such an agent fails (#287).
func TestTheHostNamesEnginesItCannotProvide(t *testing.T) {
	p := &Docker{}
	if got := p.engineProblems(context.Background(), []string{"example"}); len(got) != 1 || !strings.Contains(got[0], "switched off on this host") {
		t.Errorf("without a catalogue: %v", got)
	}
	if got := p.engineProblems(context.Background(), nil); len(got) != 0 {
		t.Errorf("nothing asked, answered %v", got)
	}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		release := map[string]any{"version": "1.0.0", "kind": "file", "url": "https://example.org/e", "binary": "bin/e",
			"integrity": "sha256:" + strings.Repeat("0", 64)}
		closed := map[string]any{"auth_env": "COVEY_TEST_DOWNLOAD_TOKEN", "auth_header": "Authorization"}
		for k, v := range release {
			closed[k] = v
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"schema": 1, "engines": []any{
			map[string]any{"name": "open", "versions": []any{release}},
			map[string]any{"name": "closed", "versions": []any{closed}},
		}})
	}))
	defer srv.Close()
	p.Engines = engines.NewSource(srv.URL, engines.FileCacheFor(t.TempDir()), quietLog())
	p.EngineStore = &engines.Store{Dir: t.TempDir()}
	got := strings.Join(p.engineProblems(context.Background(), []string{"open", "closed", "unknown"}), "\n")
	if strings.Contains(got, "engine open") || !strings.Contains(got, "COVEY_TEST_DOWNLOAD_TOKEN is not set") || !strings.Contains(got, "does not name the engine unknown") {
		t.Errorf("answered:\n%s", got)
	}
}
