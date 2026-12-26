package integration

import (
	"context"
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"

	"covey/internal/backlog"
)

// signInBrowser is a browser with a sign-in form open. It says back what it
// was given, as a page might.
type signInBrowser struct {
	fakeBrowser
	site string
	got  []string
}

func (b *signInBrowser) Login(ctx context.Context,
	lookup func(ctx context.Context, site string) (string, string, error),
	code func(ctx context.Context) (string, error),
) (map[string]any, error) {
	user, password, err := lookup(ctx, b.site)
	if err != nil {
		return nil, err
	}
	c, err := code(ctx)
	if err != nil {
		c = "none"
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	b.got = append(b.got, user, password, c)
	return map[string]any{"filled": []string{"name", "password"}, "title": "Hello " + password}, nil
}

// TestLoginWithoutSeeingIt (#961): the agent signs in with a login it never
// sees; without one it asks, and a form answers instead of a message.
func TestLoginWithoutSeeingIt(t *testing.T) {
	const word = "Kiebitz-4711"
	fake := &signInBrowser{fakeBrowser: fakeBrowser{open: true}, site: "Shop.example.org"}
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
	run := func(title, body, state string) backlog.Task {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, title, body, "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitForOr(t, title+" is "+state, 20*time.Second, func() bool { return string(s.taskState(task.ID)) == state },
			func() string { return s.recordingSummary(agent.ID) })
		return task
	}
	recorded := func(what string) (n int) {
		t.Helper()
		if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM recording_events WHERE agent_id=$1 AND payload::text LIKE '%' || $2 || '%'`,
			agent.ID, what).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}

	// None is stored: the action says so and names the key to wait under.
	waiting := run("Order paper", "[mock:action browser/login {}] [mock:block key=covey:login:Shop.example.org question=To order the paper] [mock:result ordered]", "blocked")
	if recorded("covey:login:shop.example.org") == 0 || recorded("no login is stored for shop.example.org") == 0 {
		t.Fatalf("the missing login: %s", s.recordingSummary(agent.ID))
	}
	s.srv.Nacherzaehlen(ctx)
	entries := admin.expect(http.MethodGet, base+"/thread", nil, http.StatusOK)["entries"].([]any)
	if last := entries[len(entries)-1].(map[string]any); last["kind"] != "question" || last["login"] != "shop.example.org" ||
		last["text"] != "To order the paper" || last["suggestions"] != nil {
		t.Fatalf("the question in the chat: %v", last)
	}

	// A form answers it, and only somebody who runs the agent.
	in := map[string]any{"site": "shop.example.org", "username": " ada ", "password": word, "code_key": "gezd gnbv gy3t qojq gezd gnbv gy3t qojq"}
	worker.expect(http.MethodPut, base+"/logins", in, http.StatusForbidden)
	worker.expect(http.MethodDelete, base+"/logins?site=shop.example.org", nil, http.StatusForbidden)
	for _, bad := range []map[string]any{
		{"site": "http://shop.example.org", "username": "ada", "password": word},
		{"site": "shop.example.org", "username": "ada"},
		{"site": "shop.example.org", "username": "ada", "password": word, "code_key": "123"},
	} {
		admin.expect(http.MethodPut, base+"/logins", bad, http.StatusBadRequest)
	}
	if got := s.taskState(waiting.ID); got != backlog.StateBlocked {
		t.Fatalf("a refused form moved the task: %s", got)
	}
	if got := admin.expect(http.MethodPut, base+"/logins", in, http.StatusOK); got["woken"] != 1.0 {
		t.Fatalf("stored: %v", got)
	}
	waitForOr(t, "the task went on", 20*time.Second, func() bool { return s.taskState(waiting.ID) == backlog.StateDone },
		func() string { return s.recordingSummary(agent.ID) })

	// The next time it is filled in. What the page says back is masked.
	fake.mu.Lock()
	fake.got = nil // the run that went on may have signed in as well
	fake.mu.Unlock()
	run("Order pens", "[mock:action browser/login {}] [mock:result ordered]", "done")
	fake.mu.Lock()
	got := append([]string(nil), fake.got...)
	fake.mu.Unlock()
	if len(got) != 3 || got[0] != "ada" || got[1] != word || len(got[2]) != 6 {
		t.Fatalf("filled in: %q", got)
	}
	// Refused by the site: a new one is asked for, the old one is not used.
	run("Order ink", `[mock:action browser/login {"refused":true}] [mock:result asked]`, "done")
	fake.mu.Lock()
	if len(fake.got) != 3 {
		t.Errorf("a refused login was filled in again: %q", fake.got)
	}
	fake.mu.Unlock()

	// It stands nowhere: not in the recording, a thread, a task or a list.
	if recorded(word) != 0 {
		t.Errorf("the password is in the recording")
	}
	var elsewhere int
	if err := s.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM backlog_tasks t WHERE t::text LIKE '%'||$1||'%') +
		(SELECT count(*) FROM conversation_messages m WHERE m::text LIKE '%'||$1||'%') +
		(SELECT count(*) FROM audit_log a WHERE a::text LIKE '%'||$1||'%') + (SELECT count(*) FROM secrets c WHERE c::text LIKE '%'||$1||'%')`,
		word).Scan(&elsewhere); err != nil || elsewhere != 0 {
		t.Errorf("the password is readable in %d rows, %v", elsewhere, err)
	}
	list := func() []map[string]any { return admin.expectList(http.MethodGet, base+"/logins", nil, http.StatusOK) }
	if l := list(); len(l) != 1 || l[0]["username"] != "ada" || l[0]["code"] != true ||
		strings.Contains(fmt.Sprint(l), word) {
		t.Errorf("the list: %v", l)
	}
	if l := admin.expectList(http.MethodGet, base+"/secrets", nil, http.StatusOK); len(l) != 0 {
		t.Errorf("a login among the secrets: %v", l)
	}
	admin.expect(http.MethodPut, base+"/secrets/"+url.PathEscape("login:shop.example.org"), map[string]any{"value": "x"}, http.StatusBadRequest)

	// For its site and no other.
	fake.mu.Lock()
	fake.site, fake.got = "example.org", nil
	fake.mu.Unlock()
	run("Order string", "[mock:action browser/login {}] [mock:result asked]", "done")
	fake.mu.Lock()
	if len(fake.got) != 0 {
		t.Errorf("the login of a neighbour was used: %q", fake.got)
	}
	fake.mu.Unlock()
	admin.expect(http.MethodDelete, base+"/logins?site=shop.example.org", nil, http.StatusNoContent)
	if l := list(); len(l) != 0 {
		t.Errorf("removed: %v", l)
	}
}
