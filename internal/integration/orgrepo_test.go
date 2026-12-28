package integration

import (
	"archive/tar"
	"compress/gzip"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
)

// gitHost is a GitLab with one repository, whose branch the test moves on.
type gitHost struct {
	*httptest.Server
	mu    sync.Mutex
	files map[string]string
	n     int
	token string
	// during runs while an archive is fetched.
	during func()
}

func (g *gitHost) push(files map[string]string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.files, g.n = files, g.n+1
}

func (g *gitHost) sha() string { return fmt.Sprintf("%040x", g.n) }

func newGitHost(t *testing.T) *gitHost {
	g := &gitHost{token: "read-only"}
	g.Server = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		g.mu.Lock()
		defer g.mu.Unlock()
		if r.Header.Get("Authorization") != "Bearer "+g.token {
			http.Error(w, "no", http.StatusUnauthorized)
			return
		}
		switch r.URL.EscapedPath() {
		case "/api/v4/projects/acme%2Fconfig/repository/commits/main":
			_ = json.NewEncoder(w).Encode(map[string]string{"id": g.sha(), "title": fmt.Sprintf("Change %d", g.n)})
		case "/api/v4/projects/acme%2Fconfig/repository/archive.tar.gz":
			if g.during != nil {
				g.during()
			}
			if r.URL.Query().Get("sha") != g.sha() {
				http.NotFound(w, r)
				return
			}
			gz := gzip.NewWriter(w)
			tw := tar.NewWriter(gz)
			for name, body := range g.files {
				_ = tw.WriteHeader(&tar.Header{Name: "config-1/org/" + name, Mode: 0o644, Typeflag: tar.TypeReg, Size: int64(len(body))})
				_, _ = io.WriteString(tw, body)
			}
			tw.Close()
			gz.Close()
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(g.Close)
	return g
}

func said(answer map[string]any) string {
	raw, _ := json.Marshal(answer)
	return string(raw)
}

type repoPlanView struct {
	Commit struct{ ID, Title string } `json:"commit"`
	Steps  []struct{ Op, Object, Detail string }
	Kept   []string

	Warnings    []string
	Fingerprint string
}

func (p repoPlanView) apply(t *testing.T, c *apiClient) (int, string) {
	t.Helper()
	resp := c.do(http.MethodPost, "/api/v1/org/repository/commits/"+p.Commit.ID+"/apply", map[string]string{"fingerprint": p.Fingerprint})
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(body)
}

// A connected repository (#982): read, shown, applied by a person, and nothing
// but that writes the configuration afterwards.
func TestAConnectedRepository(t *testing.T) {
	host := newGitHost(t)
	host.push(orgRepo)
	s := newStackWith(t, stackOpts{repoHTTP: host.Client()})
	admin := login(t, s, "admin@test.local", "admin-passwort")
	const at = "/api/v1/org/repository"
	connect := map[string]string{"provider": "gitlab", "url": host.URL + "/acme/config.git", "subdir": "org", "token": "wrong"}
	planNow := func() (p repoPlanView) {
		t.Helper()
		if err := json.Unmarshal([]byte(said(admin.expect(http.MethodPost, at+"/plan", nil, http.StatusOK))), &p); err != nil {
			t.Fatal(err)
		}
		return p
	}

	// Not connected, and not with a token the host refuses.
	admin.expect(http.MethodPost, at+"/plan", nil, http.StatusNotFound)
	admin.expect(http.MethodPut, at, connect, http.StatusBadGateway)
	connect["token"] = host.token
	if out := said(admin.expect(http.MethodPut, at, connect, http.StatusOK)); strings.Contains(out, host.token) || !strings.Contains(out, `"has_token":true`) {
		t.Errorf("the connection reads %s", out)
	}
	// A key neither connects nor applies.
	key, _ := createKey(t, admin, "config", 0)
	req, _ := http.NewRequest(http.MethodPost, s.http.URL+at+"/plan", nil)
	req.Header.Set("Authorization", "Bearer "+key)
	if resp, err := http.DefaultClient.Do(req); err != nil || resp.StatusCode != http.StatusForbidden {
		t.Errorf("a key got %v %v", resp, err)
	}

	// Looking changes nothing.
	first := planNow()
	if len(first.Steps) < 5 || first.Commit.Title != "Change 1" || planNow().Fingerprint != first.Fingerprint {
		t.Fatalf("the first plan: %+v", first)
	}
	admin.expect(http.MethodPost, "/api/v1/departments", map[string]string{"name": "Research"}, http.StatusCreated)

	// Approved was what was shown: the organisation has moved on, then the branch.
	if status, body := first.apply(t, admin); status != http.StatusConflict || !strings.Contains(body, "organisation has changed") {
		t.Errorf("an old plan: HTTP %d %s", status, body)
	}
	second := planNow()
	host.push(orgRepo)
	if status, body := second.apply(t, admin); status != http.StatusConflict || !strings.Contains(body, "moved on") {
		t.Errorf("an old commit: HTTP %d %s", status, body)
	}

	// Two at once: one of them is told so.
	third := planNow()
	var once sync.Once
	var meanwhile int
	host.during = func() {
		once.Do(func() {
			resp := admin.do(http.MethodDelete, at, nil)
			resp.Body.Close()
			meanwhile = resp.StatusCode
		})
	}
	if status, body := third.apply(t, admin); status != http.StatusOK {
		t.Fatalf("HTTP %d %s", status, body)
	}
	host.during = nil
	if meanwhile != http.StatusConflict {
		t.Errorf("disconnecting during a run: HTTP %d", meanwhile)
	}
	if again := planNow(); len(again.Steps) != 0 {
		t.Errorf("the same commit again changes %v", again.Steps)
	}
	if out := said(admin.expect(http.MethodGet, at, nil, http.StatusOK)); !strings.Contains(out, third.Commit.ID) || !strings.Contains(out, "admin@test.local") {
		t.Errorf("not noted what was applied: %s", out)
	}

	// Closed to everybody else, the person who applied it included.
	admin.expect(http.MethodPost, "/api/v1/departments", map[string]string{"name": "Sales"}, http.StatusLocked)
	if out := said(admin.expect(http.MethodGet, "/api/v1/org/config-source", nil, http.StatusOK)); !strings.Contains(out, `"connection":true`) || !strings.Contains(out, `"key_gone":false`) {
		t.Errorf("the source reads %s", out)
	}

	// The trail names the person and the commit.
	var runs int
	if err := s.pool.QueryRow(t.Context(), `SELECT count(*) FROM audit_log WHERE org_id=$1 AND actor_email='admin@test.local'
		AND path=$2 AND status=200`, s.orgID, at+"/commits/"+third.Commit.ID+"/apply").Scan(&runs); err != nil || runs != 1 {
		t.Errorf("%d entries, %v", runs, err)
	}

	// A directory that is wrong changes nothing and says what.
	broken := map[string]string{"covey.yaml": orgRepo["covey.yaml"], "agents/lead/agent.yaml": "display_name: Lead\nsupervisor: nobody\n"}
	host.push(broken)
	if out := said(admin.expect(http.MethodPost, at+"/plan", nil, http.StatusUnprocessableEntity)); !strings.Contains(out, "nobody") {
		t.Errorf("the reason is missing: %s", out)
	}

	// The stored token does not follow to another host.
	admin.expect(http.MethodPut, at, map[string]string{"provider": "gitlab", "url": "https://git.example.org/acme/config"}, http.StatusBadRequest)
	admin.expect(http.MethodPut, at, map[string]string{"provider": "gitlab", "url": host.URL + "/acme/config", "subdir": "org"}, http.StatusOK)

	// Disconnected, the interface has it back.
	admin.expect(http.MethodDelete, at, nil, http.StatusOK)
	admin.expect(http.MethodPost, "/api/v1/departments", map[string]string{"name": "Sales"}, http.StatusCreated)

	// While a key holds the configuration, no connection takes it.
	if _, err := s.pool.Exec(t.Context(), `INSERT INTO org_config_source (org_id, repository) VALUES ($1, 'https://git.example.org/x/y')`, s.orgID); err != nil {
		t.Fatal(err)
	}
	admin.expect(http.MethodPut, at, connect, http.StatusLocked)
}
