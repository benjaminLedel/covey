package integration

import (
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"html"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"covey/internal/backlog"
	"covey/internal/daemon"
	"covey/internal/observability"
)

// fakeBrowser stands in for the plugin's live view: a page and a list of what
// people did on it.
type fakeBrowser struct {
	mu    sync.Mutex
	open  bool
	looks int
	acts  []map[string]any
	fit   [3]float64
}

func (b *fakeBrowser) LiveFrame(context.Context, int) ([]byte, map[string]any, bool, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.looks++
	return []byte("jpeg"), map[string]any{"url": "https://shop.example.org/prices", "title": "Prices",
		"width": 1440.0, "height": 900.0, "back": true,
		"trail": []map[string]any{{"n": 7, "x": 3.0, "y": 4.0, "click": true}}}, b.open, nil
}

func (b *fakeBrowser) LiveInput(_ context.Context, e map[string]any) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.acts = append(b.acts, e)
	return nil
}

func (b *fakeBrowser) LiveFit(_ context.Context, w, h int, scale float64) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.fit = [3]float64{float64(w), float64(h), scale}
	return nil
}

func useBrowser(t *testing.T, b daemon.LiveBrowser) {
	t.Helper()
	old := daemon.LiveBrowserSource
	daemon.LiveBrowserSource = func() (daemon.LiveBrowser, bool) { return b, b != nil }
	t.Cleanup(func() { daemon.LiveBrowserSource = old })
}

// TestLiveBrowser (#887): who may watch, who may take over, that the agent
// waits meanwhile, and that the recording holds the takeover but nothing typed.
func TestLiveBrowser(t *testing.T) {
	fake := &fakeBrowser{open: true}
	useBrowser(t, fake)
	s := newStack(t)
	ctx := context.Background()
	workerID := s.mitglied(t, "work@test.local", "Worker", "member", "worker-passwort-1")
	s.mitglied(t, "view@test.local", "Viewer", "member", "viewer-passwort-1")
	secondID := s.mitglied(t, "second@test.local", "Second", "member", "second-passwort-1")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	worker := login(t, s, "work@test.local", "worker-passwort-1")
	viewer := login(t, s, "view@test.local", "viewer-passwort-1")
	second := login(t, s, "second@test.local", "second-passwort-1")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)

	agent, err := s.registry.Create(ctx, s.orgID, "researcher", "Researcher", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Researcher",
		"ACCESS.md": "- system: browser scope: console"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	base := "/api/v1/agents/" + agent.ID.String()
	page := base + "/browser"
	take := func(c *apiClient, mode string, want int) {
		t.Helper()
		c.expect(http.MethodPost, page+"/control", map[string]string{"mode": mode}, want)
	}

	if got := viewer.expect(http.MethodGet, page, nil, http.StatusOK); got["state"] != "asleep" {
		t.Fatalf("a sleeping agent: %v", got)
	}
	take(admin, "taken", http.StatusConflict)

	// console reads the plugin's own list and needs no Chromium.
	task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Look something up",
		"[mock:sleep 3s] [mock:action browser/console {}] [mock:sleep 1s] [mock:result done]", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "browser open", 20*time.Second, func() bool {
		return admin.expect(http.MethodGet, page, nil, http.StatusOK)["state"] == "open"
	})

	// Watching: every seat that reads the recording; the picture once.
	got := viewer.expect(http.MethodGet, page+"?width=800", nil, http.StatusOK)
	if got["image"] == nil || got["mode"] != "agent" || got["may_act"] != false {
		t.Fatalf("viewer: %v", got)
	}
	if p := got["page"].(map[string]any); p["title"] != "Prices" || p["back"] != true {
		t.Fatalf("page: %v", p)
	}
	if again := viewer.expect(http.MethodGet, page+"?width=800&have="+got["rev"].(string), nil, http.StatusOK); again["image"] != nil {
		t.Fatal("the same picture was sent twice")
	}
	// Watching is not acting.
	take(viewer, "taken", http.StatusForbidden)
	take(viewer, "paused", http.StatusForbidden)
	viewer.expect(http.MethodPost, page+"/input", map[string]any{"type": "reload"}, http.StatusForbidden)

	// Input needs a takeover, not only the right to one.
	admin.expect(http.MethodPost, page+"/input", map[string]any{"type": "reload"}, http.StatusConflict)
	take(admin, "paused", http.StatusOK)
	admin.expect(http.MethodPost, page+"/input", map[string]any{"type": "reload"}, http.StatusConflict)
	take(admin, "taken", http.StatusOK)
	if got := viewer.expect(http.MethodGet, page, nil, http.StatusOK); got["mode"] != "taken" || got["mine"] != false || got["by"] == "" {
		t.Fatalf("others must see who has it: %v", got)
	}
	in := func(e map[string]any, want int) {
		t.Helper()
		admin.expect(http.MethodPost, page+"/input", e, want)
	}
	in(map[string]any{"type": "click", "x": 10, "y": 20, "extra": "x"}, http.StatusNoContent)
	in(map[string]any{"type": "text", "text": "hunter2-geheim"}, http.StatusNoContent)
	in(map[string]any{"type": "navigate", "url": "https://shop.example.org/find?q=hunter2-geheim"}, http.StatusNoContent)
	in(map[string]any{"type": "navigate", "url": "file:///etc/passwd"}, http.StatusBadRequest)
	in(map[string]any{"type": "evaluate", "js": "1"}, http.StatusBadRequest)
	fake.mu.Lock()
	if len(fake.acts) != 3 || fake.acts[0]["extra"] != nil || fake.acts[1]["text"] != "hunter2-geheim" {
		t.Fatalf("acts %v", fake.acts)
	}
	fake.mu.Unlock()

	// The agent's action is due after three seconds and waits.
	time.Sleep(4 * time.Second)
	actions := func() (n int) {
		_ = s.pool.QueryRow(ctx, `SELECT count(*) FROM recording_events WHERE agent_id=$1 AND kind='action' AND payload->>'action'='browser:console'`, agent.ID).Scan(&n)
		return
	}
	if actions() != 0 || s.taskState(task.ID) == backlog.StateDone {
		t.Fatalf("the agent used the browser while a person had it (%d, %s)", actions(), s.taskState(task.ID))
	}
	take(admin, "agent", http.StatusOK)
	waitForOr(t, "the agent went on", 10*time.Second, func() bool { return actions() == 1 }, func() string { return s.recordingSummary(agent.ID) })
	admin.expect(http.MethodPost, page+"/input", map[string]any{"type": "reload"}, http.StatusConflict)

	// The recording: taken, given back, by whom — and nothing typed.
	var all string
	if err := s.pool.QueryRow(ctx, `SELECT string_agg(payload::text, ' ' ORDER BY id) FROM recording_events
		WHERE agent_id=$1 AND payload->>'status' LIKE 'browser_%'`, agent.ID).Scan(&all); err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"browser_paused", "browser_taken", "browser_returned", s.adminID.String(), "https://shop.example.org/find", `"typed": true`} {
		if !strings.Contains(all, want) {
			t.Fatalf("the recording misses %q: %s", want, all)
		}
	}
	var leaks int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM recording_events WHERE payload::text LIKE '%hunter2%'`).Scan(&leaks); err != nil || leaks != 0 {
		t.Fatalf("typed text in the recording: %d %v", leaks, err)
	}

	// Scoped access: the recording is the owner's, so is the live view; and
	// a grant to work is not one to read along.
	admin.expect(http.MethodPut, "/api/v1/org/access", map[string]string{"model": "scoped"}, http.StatusOK)
	admin.expect(http.MethodPut, base+"/access", map[string]any{"visibility": "private",
		"grants": []map[string]string{{"subject_kind": "human", "subject_id": workerID.String(), "level": "work"},
			{"subject_kind": "human", "subject_id": secondID.String(), "level": "own"}}}, http.StatusOK)
	viewer.expect(http.MethodGet, page, nil, http.StatusNotFound)
	worker.expect(http.MethodGet, page, nil, http.StatusForbidden)
	take(worker, "taken", http.StatusForbidden)

	// Two people: one has it, the other does not get it, and cannot give it
	// back for them. The picture is withheld at the minimal depth.
	if _, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Again", "[mock:sleep 6s] [mock:result done]", "manual", 3); err != nil {
		t.Fatal(err)
	}
	waitFor(t, "browser open again", 20*time.Second, func() bool {
		return second.expect(http.MethodGet, page, nil, http.StatusOK)["state"] == "open"
	})
	take(admin, "taken", http.StatusOK)
	take(second, "taken", http.StatusConflict)
	take(second, "agent", http.StatusConflict)
	second.expect(http.MethodPost, page+"/input", map[string]any{"type": "reload"}, http.StatusConflict)
	if _, err := s.pool.Exec(ctx, `UPDATE organizations SET recording_level='minimal' WHERE id=$1`, s.orgID); err != nil {
		t.Fatal(err)
	}
	if got := admin.expect(http.MethodGet, page, nil, http.StatusOK); got["state"] != "withheld" || got["image"] != nil || got["may_act"] != false {
		t.Fatalf("minimal depth: %v", got)
	}
	admin.expect(http.MethodPost, page+"/input", map[string]any{"type": "reload"}, http.StatusForbidden)

	// The run ends, the sandbox goes, and the takeover with it.
	// It would stay for the person who has the browser (#954); so it is ended.
	waitFor(t, "takeover ended with the sandbox", 20*time.Second, func() bool {
		s.orch.Unpark(agent.ID)
		var n int
		_ = s.pool.QueryRow(ctx, `SELECT count(*) FROM recording_events WHERE agent_id=$1 AND payload->>'reason'='sandbox ended'`, agent.ID).Scan(&n)
		return n == 1
	})
}

// TestLastPageStays (#929): nobody watched, the sandbox is gone, and the page
// the agent was on is still there — unless it is recorded at the minimal depth.
func TestLastPageStays(t *testing.T) {
	useBrowser(t, &fakeBrowser{open: true})
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "reader", "Reader", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Reader", "ACCESS.md": "- system: browser scope: console"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	page := "/api/v1/agents/" + agent.ID.String() + "/browser"
	run := func() {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Look", "[mock:action browser/console {}] [mock:sleep 2s] [mock:result done]", "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitFor(t, "asleep again", 25*time.Second, func() bool {
			var status string
			_ = s.pool.QueryRow(ctx, `SELECT status FROM agents WHERE id=$1`, agent.ID).Scan(&status)
			return s.taskState(task.ID) == backlog.StateDone && status == "sleeping"
		})
	}
	set := func(level string) {
		t.Helper()
		if _, err := s.pool.Exec(ctx, `UPDATE organizations SET recording_level=$2 WHERE id=$1`, s.orgID, level); err != nil {
			t.Fatal(err)
		}
	}
	var before string
	if err := s.pool.QueryRow(ctx, `SELECT recording_level FROM organizations WHERE id=$1`, s.orgID).Scan(&before); err != nil {
		t.Fatal(err)
	}
	set("minimal")
	run()
	set(before)
	if got := admin.expect(http.MethodGet, page, nil, http.StatusOK); got["page"] != nil {
		t.Fatalf("kept at the minimal depth: %v", got)
	}
	run()
	got := admin.expect(http.MethodGet, page, nil, http.StatusOK)
	if got["state"] == "open" || got["image"] == nil || got["at"] == nil || got["page"].(map[string]any)["title"] != "Prices" {
		t.Fatalf("the last page: %v", got)
	}
	if again := admin.expect(http.MethodGet, page+"?have="+got["rev"].(string), nil, http.StatusOK); again["image"] != nil {
		t.Fatal("the same picture was sent twice")
	}
	if _, err := s.pool.Exec(ctx, `UPDATE organizations SET recording_retention_days=1 WHERE id=$1`, s.orgID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE agent_last_pages SET taken_at=now()-interval '2 days'`); err != nil {
		t.Fatal(err)
	}
	if _, err := observability.NewStore(s.pool).CleanupRecordings(ctx); err != nil {
		t.Fatal(err)
	}
	if got := admin.expect(http.MethodGet, page, nil, http.StatusOK); got["page"] != nil {
		t.Fatal("the page outlived the retention")
	}
}

// TestLiveBrowserUnsupported: a plugin without a live view says so.
func TestLiveBrowserUnsupported(t *testing.T) {
	useBrowser(t, nil)
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	agent, err := s.registry.Create(ctx, s.orgID, "old", "Old", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	page := "/api/v1/agents/" + agent.ID.String() + "/browser"
	// Every agent has one (#949), until its organisation or its ACCESS.md says no.
	if got := admin.expect(http.MethodGet, page, nil, http.StatusOK); got["state"] != "asleep" {
		t.Fatalf("a new agent has a browser: %v", got)
	}
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": false}, http.StatusOK)
	if got := admin.expect(http.MethodGet, page, nil, http.StatusOK); got["state"] != "unequipped" || got["enabled"] != nil {
		t.Fatalf("switched off for the organisation: %v", got)
	}
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	config := "/api/v1/agents/" + agent.ID.String() + "/config"
	admin.expect(http.MethodPut, config, map[string]any{"files": map[string]string{"SOUL.md": "# Old", "ACCESS.md": "- system: browser scope: none"}}, http.StatusOK)
	if got := admin.expect(http.MethodGet, page, nil, http.StatusOK); got["state"] != "unequipped" || got["enabled"] != true {
		t.Fatalf("taken from the agent: %v", got)
	}
	// Read and saved again, it stays without; a file that never mentions the
	// browser has it.
	files := admin.expect(http.MethodGet, config, nil, http.StatusOK)["files"]
	admin.expect(http.MethodPut, config, map[string]any{"files": files}, http.StatusOK)
	if got := admin.expect(http.MethodGet, page, nil, http.StatusOK); got["state"] != "unequipped" {
		t.Fatalf("the refusal was lost on the way through the editor: %v", got)
	}
	admin.expect(http.MethodPut, config, map[string]any{"files": map[string]string{"SOUL.md": "# Old", "ACCESS.md": "- system: zammad"}}, http.StatusOK)
	if got := admin.expect(http.MethodGet, page, nil, http.StatusOK); got["state"] != "asleep" {
		t.Fatalf("not mentioned, so it is there: %v", got)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Old", "ACCESS.md": "- system: browser"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Work", "[mock:sleep 4s] [mock:result done]", "manual", 3); err != nil {
		t.Fatal(err)
	}
	waitFor(t, "unsupported", 20*time.Second, func() bool {
		return admin.expect(http.MethodGet, page, nil, http.StatusOK)["state"] == "unsupported"
	})
	admin.expect(http.MethodPost, page+"/control", map[string]string{"mode": "taken"}, http.StatusConflict)
}

// TestLiveBrowserForReal drives a real Chromium through the whole way: the
// agent opens a page, a person sees it, takes over, fills the field and
// follows the link, and gives it back. It runs once the plugin that is
// compiled in can be watched.
func TestLiveBrowserForReal(t *testing.T) {
	if _, ok := daemon.LiveBrowserSource(); !ok {
		t.Skip("the browser plugin compiled in has no live view")
	}
	t.Setenv("COVEY_BROWSER_CHROME_PATH", findChrome(t))
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		if r.URL.Path == "/found" {
			_, _ = fmt.Fprintf(w, "<!doctype html><title>Found %s</title>", html.EscapeString(r.URL.Query().Get("q")))
			return
		}
		_, _ = w.Write([]byte(`<!doctype html><title>Prices</title><style>body{margin:0;font:18px sans-serif}
			header{background:#22304f;color:#fff;padding:14px 24px}form{padding:24px}input{font:inherit;padding:8px;width:300px}</style>
			<header>Nordversand</header><form action="/found"><h2>Prices</h2><input name="q" id="q" value=""></form>`))
	}))
	t.Cleanup(srv.Close)
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "researcher", "Researcher", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Researcher",
		"ACCESS.md": "- system: browser scope: navigate,click,content"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Compare prices",
		`[mock:action browser/navigate {"url":"`+srv.URL+`"}] [mock:action browser/click {"selector":"#q"}] [mock:sleep 6s]`+
			` [mock:action browser/content {}] [mock:result done]`, "manual", 3); err != nil {
		t.Fatal(err)
	}
	page := "/api/v1/agents/" + agent.ID.String() + "/browser"
	var got map[string]any
	see := func(what string, ok func(p map[string]any) bool) {
		t.Helper()
		waitFor(t, what, 30*time.Second, func() bool {
			got = admin.expect(http.MethodGet, page+"?width=900", nil, http.StatusOK)
			p, _ := got["page"].(map[string]any)
			return got["state"] == "open" && ok(p)
		})
	}
	// The pointer is seen on its way as well, so wait for where it clicked.
	see("the agent's click", func(p map[string]any) bool {
		trail, _ := p["trail"].([]any)
		return p["title"] == "Prices" && len(trail) > 0 && trail[len(trail)-1].(map[string]any)["click"] == true
	})
	img, _ := base64.StdEncoding.DecodeString(got["image"].(string))
	if cfg, err := jpeg.DecodeConfig(bytes.NewReader(img)); err != nil || cfg.Width != 900 {
		t.Fatalf("picture %d wide: %v", cfg.Width, err)
	}
	if p := os.Getenv("COVEY_TEST_FRAME"); p != "" {
		_ = os.WriteFile(p, img, 0o600)
	}
	if steps := got["steps"].([]any); len(steps) != 2 || steps[1].(map[string]any)["target"] != "#q" {
		t.Fatalf("steps %v", steps)
	}
	at := got["page"].(map[string]any)
	admin.expect(http.MethodPost, page+"/control", map[string]string{"mode": "taken"}, http.StatusOK)
	for _, e := range []map[string]any{{"type": "click", "x": at["x"], "y": at["y"]},
		{"type": "text", "text": "parcel"}, {"type": "key", "key": "Enter"}} {
		admin.expect(http.MethodPost, page+"/input", e, http.StatusNoContent)
	}
	see("the person's search", func(p map[string]any) bool { return p["title"] == "Found parcel" })
	admin.expect(http.MethodPost, page+"/control", map[string]string{"mode": "agent"}, http.StatusOK)
	waitFor(t, "the agent went on", 30*time.Second, func() bool {
		var n int
		_ = s.pool.QueryRow(ctx, `SELECT count(*) FROM recording_events WHERE agent_id=$1 AND kind='action'
			AND payload->>'action'='browser:content' AND (payload->>'ok')::bool`, agent.ID).Scan(&n)
		return n == 1
	})
}

// TestBrowserForAPerson (#954): somebody who may act opens the browser while
// the agent sleeps, without a task and without a model; the page takes the size
// of their window; a task runs in the same sandbox, and the browser is still
// there afterwards.
func TestBrowserForAPerson(t *testing.T) {
	fake := &fakeBrowser{}
	useBrowser(t, fake)
	s := newStack(t)
	ctx := context.Background()
	s.mitglied(t, "view@test.local", "Viewer", "member", "viewer-passwort-1")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	viewer := login(t, s, "view@test.local", "viewer-passwort-1")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "researcher", "Researcher", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Researcher"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	page := "/api/v1/agents/" + agent.ID.String() + "/browser"
	state := func() any { return admin.expect(http.MethodGet, page, nil, http.StatusOK)["state"] }

	viewer.expect(http.MethodPost, page+"/open", nil, http.StatusForbidden)
	if resp := admin.do(http.MethodPost, page+"/open", nil); resp.StatusCode != http.StatusAccepted {
		t.Fatalf("open: HTTP %d", resp.StatusCode)
	} else {
		_ = resp.Body.Close()
	}
	waitForOr(t, "the sandbox is up", 20*time.Second, func() bool { return state() == "none" }, func() string { return s.recordingSummary(agent.ID) })
	admin.expect(http.MethodPost, page+"/control", map[string]string{"mode": "taken"}, http.StatusOK)
	admin.expect(http.MethodPost, page+"/input", map[string]any{"type": "navigate", "url": "https://shop.example.org/"}, http.StatusNoContent)
	fake.mu.Lock()
	fake.open = true
	fake.mu.Unlock()
	admin.expect(http.MethodPost, page+"/input", map[string]any{"type": "drag", "x": 1, "y": 2, "tx": 3, "ty": 4}, http.StatusNoContent)

	time.Sleep(400 * time.Millisecond)
	got := admin.expect(http.MethodGet, page+"?width=1200&w=600&h=500", nil, http.StatusOK)
	if got["state"] != "open" || got["mine"] != true {
		t.Fatalf("after opening: %v", got)
	}
	if tr := got["page"].(map[string]any)["trail"].([]any); tr[0].(map[string]any)["n"] != 7.0 {
		t.Fatalf("trail %v", tr)
	}
	fake.mu.Lock()
	if fake.fit != [3]float64{720, 600, 2} {
		t.Errorf("fitted to %v", fake.fit)
	}
	if n := len(fake.acts); n != 2 || fake.acts[1]["tx"] != 3.0 {
		t.Errorf("acts %v", fake.acts)
	}
	fake.mu.Unlock()
	var tasks int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM backlog_tasks WHERE agent_id=$1`, agent.ID).Scan(&tasks); err != nil || tasks != 0 {
		t.Fatalf("%d tasks, %v", tasks, err)
	}

	admin.expect(http.MethodPost, page+"/control", map[string]string{"mode": "agent"}, http.StatusOK)
	task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Look something up", "[mock:result done]", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	s.orch.EnsureRunning(agent.ID)
	waitForOr(t, "the task ran", 20*time.Second, func() bool { return s.taskState(task.ID) == backlog.StateDone }, func() string { return s.recordingSummary(agent.ID) })
	time.Sleep(700 * time.Millisecond)
	if state() != "open" {
		t.Fatalf("the browser is gone with the task: %v", state())
	}
	var starts int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM recording_events WHERE agent_id=$1 AND payload->>'status'='triggered'`, agent.ID).Scan(&starts); err != nil || starts != 2 {
		t.Fatalf("%d wakes, %v", starts, err)
	}
	s.orch.Unpark(agent.ID)
	waitFor(t, "asleep", 10*time.Second, func() bool { return state() == "asleep" })
}

// TestAgentAsksAPersonToItsBrowser (#959): a step only a person can do. The
// page stays although the work is over, the question leads to the browser, and
// "done" wakes the task in its session; giving back alone does not.
func TestAgentAsksAPersonToItsBrowser(t *testing.T) {
	useBrowser(t, &fakeBrowser{open: true})
	s := newStack(t)
	ctx := context.Background()
	s.mitglied(t, "view@test.local", "Viewer", "member", "viewer-passwort-1")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	viewer := login(t, s, "view@test.local", "viewer-passwort-1")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "clerk", "Clerk", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Clerk"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE agents SET supervisor_id=$2 WHERE id=$1`, agent.ID, s.adminID); err != nil {
		t.Fatal(err)
	}
	page := "/api/v1/agents/" + agent.ID.String() + "/browser"
	look := func() map[string]any { return admin.expect(http.MethodGet, page, nil, http.StatusOK) }
	ask := func(title string) *backlog.Task {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, title,
			"[mock:block key=covey:browser question=Please confirm that you are no robot] [mock:result sent]", "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitForOr(t, "the task waits", 20*time.Second, func() bool { return s.taskState(task.ID) == backlog.StateBlocked },
			func() string { return s.recordingSummary(agent.ID) })
		return &task
	}
	asleep := func() bool {
		var status string
		_ = s.pool.QueryRow(ctx, `SELECT status FROM agents WHERE id=$1`, agent.ID).Scan(&status)
		return status == "sleeping"
	}

	task := ask("Send the form")
	waitFor(t, "the run is over", 10*time.Second, asleep)
	// Nobody has looked so far, and the page is still there.
	if got := look(); got["state"] != "open" || got["asks"] != "Please confirm that you are no robot" {
		t.Fatalf("the browser of a waiting task: %v", got)
	}
	s.srv.Nacherzaehlen(ctx)
	entries := admin.expect(http.MethodGet, "/api/v1/agents/"+agent.ID.String()+"/thread", nil, http.StatusOK)["entries"].([]any)
	if last := entries[len(entries)-1].(map[string]any); last["kind"] != "question" || last["browser"] != true {
		t.Fatalf("the question in the chat: %v", last)
	}

	viewer.expect(http.MethodPost, page+"/control", map[string]any{"mode": "agent", "done": true}, http.StatusForbidden)
	admin.expect(http.MethodPost, page+"/control", map[string]any{"mode": "taken"}, http.StatusOK)
	admin.expect(http.MethodPost, page+"/control", map[string]any{"mode": "agent"}, http.StatusOK)
	time.Sleep(300 * time.Millisecond)
	if got := s.taskState(task.ID); got != backlog.StateBlocked {
		t.Fatalf("giving back alone moved the task: %s", got)
	}
	admin.expect(http.MethodPost, page+"/control", map[string]any{"mode": "taken"}, http.StatusOK)
	admin.expect(http.MethodPost, page+"/control", map[string]any{"mode": "agent", "done": true}, http.StatusOK)
	waitForOr(t, "the task went on", 20*time.Second, func() bool { return s.taskState(task.ID) == backlog.StateDone },
		func() string { return s.recordingSummary(agent.ID) })
	if got := look(); got["asks"] != nil || got["mode"] != "agent" {
		t.Fatalf("afterwards: %v", got)
	}
	var sandboxes, resumed int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FILTER (WHERE payload->>'status'='browser_done'),
		count(*) FILTER (WHERE payload->>'text' LIKE 'Resuming session%says the step you asked for is done%')
		FROM recording_events WHERE task_id=$1`, task.ID).Scan(&sandboxes, &resumed); err != nil || sandboxes != 1 || resumed != 1 {
		t.Fatalf("recorded %d, resumed %d, %v", sandboxes, resumed, err)
	}
	// Said twice, it is only given back.
	admin.expect(http.MethodPost, page+"/control", map[string]any{"mode": "agent", "done": true}, http.StatusOK)

	// An agent whose browser is not shown asks an ordinary question.
	if _, err := s.pool.Exec(ctx, `UPDATE organizations SET recording_level='minimal' WHERE id=$1`, s.orgID); err != nil {
		t.Fatal(err)
	}
	hidden := ask("Send another")
	var key string
	if err := s.pool.QueryRow(ctx, `SELECT correlation_key FROM backlog_tasks WHERE id=$1`, hidden.ID).Scan(&key); err != nil || key != "question:"+hidden.ID.String() {
		t.Fatalf("key %q, %v", key, err)
	}
}
