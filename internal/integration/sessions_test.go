package integration

import (
	"context"
	"fmt"
	"maps"
	"net/http"
	"strings"
	"testing"
	"time"
)

// cookieBrowser is a browser with a jar. A sandbox that starts brings an empty
// one, and the first use asks for what is kept.
type cookieBrowser struct {
	fakeBrowser
	load func(ctx context.Context) (map[string][]byte, error)
	site string
	jar  map[string]string
	// began is what each browser had when it started.
	began []map[string]string
}

func (b *cookieBrowser) SessionsFrom(load func(ctx context.Context) (map[string][]byte, error)) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.load, b.jar = load, nil
}

func (b *cookieBrowser) start(ctx context.Context) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.jar != nil {
		return
	}
	kept, _ := b.load(ctx)
	b.jar = map[string]string{}
	for s, v := range kept {
		b.jar[s] = string(v)
	}
	b.began = append(b.began, maps.Clone(b.jar))
}

func (b *cookieBrowser) SessionSite(context.Context) (string, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.site, nil
}

func (b *cookieBrowser) Sessions(_ context.Context, sites []string) (map[string][]byte, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.jar == nil {
		return nil, nil
	}
	out := map[string][]byte{}
	for _, s := range sites {
		if v, ok := b.jar[s]; ok {
			out[s] = []byte(v)
		}
	}
	return out, nil
}

func (b *cookieBrowser) DropSession(_ context.Context, site string) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	delete(b.jar, site)
	return nil
}

// Login lets in with a new cookie each time, as a site that renews it.
func (b *cookieBrowser) Login(ctx context.Context,
	lookup func(ctx context.Context, site string) (string, string, error),
	_ func(ctx context.Context) (string, error),
) (map[string]any, error) {
	b.start(ctx)
	if _, _, err := lookup(ctx, "shop.example.org"); err != nil {
		return nil, err
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	b.jar["example.org"] = fmt.Sprintf(`"Kranich-%d"`, len(b.began))
	b.jar["tracker.example.net"] = `"Kranich-t"`
	return map[string]any{"filled": []string{"name", "password"}, "form_gone": true}, nil
}

// TestStayingSignedIn (#980): a session outlives the sandbox, sealed; a person
// decides about theirs; signing out and a guard rail end it.
func TestStayingSignedIn(t *testing.T) {
	fake := &cookieBrowser{fakeBrowser: fakeBrowser{open: true}, site: "example.org"}
	useBrowser(t, fake)
	s := newStack(t)
	ctx := context.Background()
	s.mitglied(t, "work@test.local", "Worker", "member", "worker-passwort-1")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	worker := login(t, s, "work@test.local", "worker-passwort-1")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "buyer", "Buyer", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Buyer"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE agents SET supervisor_id=$2 WHERE id=$1`, agent.ID, s.adminID); err != nil {
		t.Fatal(err)
	}
	base := "/api/v1/agents/" + agent.ID.String()
	task := func(title, body, state string) {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, title, body, "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitForOr(t, title+" is "+state, 20*time.Second, func() bool { return string(s.taskState(task.ID)) == state },
			func() string { return s.recordingSummary(agent.ID) })
	}
	asleep := func() {
		t.Helper()
		waitFor(t, "asleep", 25*time.Second, func() bool {
			var status string
			_ = s.pool.QueryRow(ctx, `SELECT status FROM agents WHERE id=$1`, agent.ID).Scan(&status)
			return status == "sleeping"
		})
	}
	signIn := func(title string) {
		t.Helper()
		task(title, "[mock:action browser/login {}] [mock:result done]", "done")
		asleep()
	}
	began := func(i int) string {
		t.Helper()
		fake.mu.Lock()
		defer fake.mu.Unlock()
		if len(fake.began) <= i {
			t.Fatalf("%d browsers have started, want %d", len(fake.began), i+1)
		}
		return fmt.Sprint(fake.began[i])
	}
	list := func() string {
		t.Helper()
		var out []string
		for _, l := range admin.expectList(http.MethodGet, base+"/sessions", nil, http.StatusOK) {
			if l["since"] == nil || strings.Contains(fmt.Sprint(l), "Kranich") {
				t.Fatalf("listed: %v", l)
			}
			by, _ := l["by"].(string)
			out = append(out, l["site"].(string)+":"+by)
		}
		return strings.Join(out, " ")
	}
	admin.expect(http.MethodPut, base+"/logins", map[string]any{"site": "shop.example.org", "username": "ada", "password": "x"}, http.StatusOK)

	// Signed in once, in again the next time, with what the site renewed. A
	// site nobody signed in to is not kept.
	signIn("First")
	if got := list(); got != "example.org:" {
		t.Fatalf("kept: %q", got)
	}
	signIn("Second")
	signIn("Third")
	if a, b, c := began(0), began(1), began(2); a != "map[]" || b != `map[example.org:"Kranich-1"]` || c != `map[example.org:"Kranich-2"]` {
		t.Fatalf("the browsers began with %s, %s, %s", a, b, c)
	}

	// A person signs in on another site and lets the agent stay.
	task("Pay", "[mock:action browser/login {}] [mock:block key=covey:browser question=Please sign in] [mock:result paid]", "blocked")
	asleep()
	control := func(body map[string]any) map[string]any {
		t.Helper()
		return admin.expect(http.MethodPost, base+"/browser/control", body, http.StatusOK)
	}
	control(map[string]any{"mode": "taken"})
	if got := admin.expect(http.MethodGet, base+"/browser", nil, http.StatusOK); got["may_keep"] != true {
		t.Fatalf("the one who holds it: %v", got)
	}
	fake.mu.Lock()
	fake.site = "example.com"
	fake.mu.Unlock()
	if got := control(map[string]any{"mode": "agent", "keep": true}); got["kept"] != "" || got["not_kept"] == "" {
		t.Fatalf("kept without a cookie: %v", got)
	}
	control(map[string]any{"mode": "taken"})
	fake.mu.Lock()
	fake.jar["example.com"] = `"Kranich-p"`
	fake.mu.Unlock()
	if got := control(map[string]any{"mode": "agent", "done": true, "keep": true}); got["kept"] != "example.com" {
		t.Fatalf("handed back: %v", got)
	}
	if got := list(); !strings.HasPrefix(got, "example.com:") || got == "example.com: example.org:" {
		t.Fatalf("by a person: %q", got)
	}
	asleep()

	// It stands nowhere in the clear, and with no other secret.
	var elsewhere int
	if err := s.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM recording_events e WHERE e::text LIKE '%Kranich%') +
		(SELECT count(*) FROM audit_log a WHERE a::text LIKE '%Kranich%') + (SELECT count(*) FROM secrets c WHERE c::text LIKE '%Kranich%')`).
		Scan(&elsewhere); err != nil || elsewhere != 0 {
		t.Errorf("a session is readable in %d rows, %v", elsewhere, err)
	}
	if l := admin.expectList(http.MethodGet, base+"/secrets", nil, http.StatusOK); len(l) != 0 {
		t.Errorf("a session among the secrets: %v", l)
	}

	// Signed out: gone from the open browser and from the next one.
	worker.expect(http.MethodGet, base+"/sessions", nil, http.StatusForbidden)
	worker.expect(http.MethodDelete, base+"/sessions?site=example.com", nil, http.StatusForbidden)
	admin.expect(http.MethodDelete, base+"/sessions?site=example.com", nil, http.StatusNoContent)
	admin.expect(http.MethodDelete, base+"/sessions?site=example.com", nil, http.StatusNotFound)
	if got := list(); got != "example.org:" {
		t.Fatalf("after signing out: %q", got)
	}

	// A guard rail on signing in holds for a kept session as well.
	asleep()
	before := len(fake.began)
	if _, err := s.rails.Create(ctx, railRule(s.orgID, "require_approval", "browser:login")); err != nil {
		t.Fatal(err)
	}
	fake.SessionsFrom(fake.load)
	admin.expect(http.MethodPost, base+"/browser/open", nil, http.StatusAccepted)
	waitFor(t, "the browser is up", 25*time.Second, func() bool {
		return admin.expect(http.MethodGet, base+"/browser", nil, http.StatusOK)["state"] == "open"
	})
	fake.start(ctx)
	if got := began(before); got != "map[]" {
		t.Errorf("handed out past the guard rail: %s", got)
	}

	// Without the login the session goes too.
	admin.expect(http.MethodDelete, base+"/logins?site=shop.example.org", nil, http.StatusNoContent)
	if got := list(); got != "" {
		t.Errorf("the login is removed, the session is not: %q", got)
	}
}
