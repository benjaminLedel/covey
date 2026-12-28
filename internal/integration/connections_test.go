package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
)

// fakeGoogle signs people in and has one mailbox behind it.
type fakeGoogle struct {
	*httptest.Server
	mu       sync.Mutex
	email    string
	scope    string
	expires  int
	refused  bool // the sign-in no longer holds
	tokens   []url.Values
	asked    []string
	sent     []string // the bodies of what was posted
	revoked  []string
	rejected int               // refuse this many requests with 401
	answers  map[string]string // by path
}

func newFakeGoogle(t *testing.T) *fakeGoogle {
	g := &fakeGoogle{email: "bo.private@example.org", expires: 3600}
	g.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		g.mu.Lock()
		defer g.mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/token":
			_ = r.ParseForm()
			g.tokens = append(g.tokens, r.PostForm)
			if g.refused {
				w.WriteHeader(http.StatusBadRequest)
				io.WriteString(w, `{"error":"invalid_grant","error_description":"Token has been revoked."}`)
				return
			}
			n := len(g.tokens)
			_ = json.NewEncoder(w).Encode(map[string]any{"access_token": fmt.Sprintf("at-%d", n), "refresh_token": fmt.Sprintf("rt-%d", n),
				"expires_in": g.expires, "token_type": "Bearer", "scope": g.scope})
		case "/me":
			_ = json.NewEncoder(w).Encode(map[string]string{"email": g.email})
		case "/revoke":
			_ = r.ParseForm()
			g.revoked = append(g.revoked, r.PostForm.Get("token"))
		default:
			if g.rejected > 0 {
				g.rejected--
				w.WriteHeader(http.StatusUnauthorized)
				return
			}
			g.asked = append(g.asked, r.Header.Get("Authorization")+" "+r.Method+" "+r.URL.Path)
			if r.Method == http.MethodPost {
				b, _ := io.ReadAll(r.Body)
				g.sent = append(g.sent, string(b))
			}
			if a := g.answers[r.URL.Path]; a != "" {
				io.WriteString(w, a)
				return
			}
			io.WriteString(w, `{}`)
		}
	}))
	t.Cleanup(g.Close)
	return g
}

func (g *fakeGoogle) requests() []string {
	g.mu.Lock()
	defer g.mu.Unlock()
	out := g.asked
	g.asked = nil
	return out
}

func (g *fakeGoogle) set(f func()) {
	g.mu.Lock()
	defer g.mu.Unlock()
	f()
}

const (
	gmailRead   = "https://www.googleapis.com/auth/gmail.readonly"
	gmailModify = "https://www.googleapis.com/auth/gmail.modify"
)

// TestWorkingInTheAccountOfAPerson (#985): the person signs in themselves, the
// agent reaches the account in their tasks alone and as far as they allowed.
func TestWorkingInTheAccountOfAPerson(t *testing.T) {
	g := newFakeGoogle(t)
	s := newStack(t)
	ctx := context.Background()
	s.connect.Providers["google"].MoveTo(g.URL)
	bo := s.mitglied(t, "bo@test.local", "Bo", "member", "bo-passwort-123")
	admin, his := login(t, s, "admin@test.local", "admin-passwort"), login(t, s, "bo@test.local", "bo-passwort-123")
	agent, err := s.registry.Create(ctx, s.orgID, "assistant", "Assistant", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	// ACCESS.md gives nobody the account of a person.
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Assistant", "ACCESS.md": "- system: google\n  scope: [mail:read]\n"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	const mine = "/api/v1/me/connections"
	share := mine + "/google/agents/" + agent.ID.String()
	task := func(by *uuid.UUID, title, body string) backlog.Task {
		t.Helper()
		var task backlog.Task
		var err error
		if by == nil {
			task, err = s.backlog.Create(ctx, s.orgID, agent.ID, title, body, "webhook:trigger", 3)
		} else {
			task, err = s.backlog.CreateBy(ctx, s.orgID, agent.ID, *by, title, body, "manual", 3)
		}
		if err != nil {
			t.Fatal(err)
		}
		return task
	}
	ends := func(task backlog.Task, state string) {
		t.Helper()
		waitForOr(t, task.Title+" is "+state, 8*time.Second, func() bool { return string(s.taskState(task.ID)) == state },
			func() string { return s.recordingSummary(agent.ID) })
	}
	const read, send = "[mock:action google/list_mail_folders {}] [mock:result read]", `[mock:action google/send_mail {"to":"cy@example.org","subject":"Hi"}] [mock:result sent]`

	// Not offered until the operator has registered covey with Google.
	if got := his.expect(http.MethodGet, mine, nil, http.StatusOK); len(got["offered"].([]any)) != 0 {
		t.Fatalf("offered: %v", got)
	}
	want := map[string]any{"capabilities": []string{"mail:write"}, "agent_id": agent.ID}
	his.expect(http.MethodPost, mine+"/google", want, http.StatusNotFound)
	if _, err := s.pool.Exec(ctx, `UPDATE accounts SET platform_role='system_admin' WHERE email='admin@test.local'`); err != nil {
		t.Fatal(err)
	}
	admin = login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPut, "/api/v1/platform/settings/connect.google_client_id", map[string]string{"value": "covey-test.apps.example"}, http.StatusOK)
	admin.expect(http.MethodPut, "/api/v1/platform/settings/connect.google_client_secret", map[string]string{"value": "client-secret"}, http.StatusOK)

	// The agent asks, and Bo connects from there.
	asks := task(&bo, "Look at my mail", "[mock:action google/list_mail_folders {}] [mock:block key=covey:connect:google question=To see your mail] [mock:result read]")
	ends(asks, "blocked")
	if got, err := s.backlog.Get(ctx, asks.ID); err != nil || got.CorrelationKey == nil || *got.CorrelationKey != "covey:connect:google" {
		t.Fatalf("it waits for %v, %v", got.CorrelationKey, err)
	}
	if got := g.requests(); len(got) != 0 {
		t.Fatalf("reached without a connection: %v", got)
	}

	start := func(c *apiClient, body map[string]any) url.Values {
		t.Helper()
		u, err := url.Parse(c.expect(http.MethodPost, mine+"/google", body, http.StatusOK)["url"].(string))
		if err != nil {
			t.Fatal(err)
		}
		return u.Query()
	}
	finish := func(c *apiClient, q url.Values, status int) map[string]any {
		t.Helper()
		return c.expect(http.MethodPost, mine+"/finish", map[string]string{"state": q.Get("state"), "code": "the-code"}, status)
	}
	q := start(his, want)
	if q.Get("code_challenge_method") != "S256" || q.Get("access_type") != "offline" || !strings.HasSuffix(q.Get("redirect_uri"), "/api/connect/callback") ||
		!strings.Contains(q.Get("scope"), gmailModify) || strings.Contains(q.Get("scope"), "drive") || strings.Contains(q.Get("scope"), gmailRead) {
		t.Fatalf("asked for: %v", q)
	}
	// Someone who follows Bo's link connects nothing, and neither does a second try.
	g.set(func() { g.scope = gmailRead }) // Bo unticked sending
	finish(admin, q, http.StatusBadRequest)
	if got := admin.expect(http.MethodGet, mine, nil, http.StatusOK); len(got["connections"].([]any)) != 0 {
		t.Fatalf("a link connected somebody else's login: %v", got)
	}
	got := finish(his, q, http.StatusOK)["connection"].(map[string]any)
	if got["email"] != g.email || fmt.Sprint(got["capabilities"]) != "[mail:read]" || len(got["agents"].([]any)) != 1 {
		t.Fatalf("connected: %v", got)
	}
	finish(his, q, http.StatusBadRequest)
	g.set(func() {
		if v := g.tokens[0]; v.Get("code_verifier") == "" || v.Get("client_secret") != "client-secret" {
			t.Errorf("the code was redeemed with %v", v)
		}
	})
	ends(asks, "done")
	if got := g.requests(); len(got) != 1 {
		t.Fatalf("it went on and asked: %v", got)
	}

	// His tasks reach it, with what he allowed; nobody else's do.
	ends(task(&bo, "Read", read), "done")
	if got := g.requests(); len(got) != 1 || got[0] != "Bearer at-1 GET /gmail/v1/users/me/labels" {
		t.Fatalf("asked: %v", got)
	}
	for title, by := range map[string]*uuid.UUID{"For Ada": &s.adminID, "From outside": nil} {
		ends(task(by, title, read), "done")
	}
	ends(task(&bo, "Send", send), "done")
	if got := g.requests(); len(got) != 0 {
		t.Fatalf("reached what was not allowed: %v", got)
	}

	// What the agent reads about it: the account and its actions in Bo's task,
	// nothing where the work is for nobody.
	prompt := func(by *uuid.UUID, title string) string {
		t.Helper()
		shown := task(by, title, "[mock:prompt]")
		ends(shown, "done")
		got, err := s.backlog.Get(ctx, shown.ID)
		if err != nil || got.Result == nil {
			t.Fatalf("no prompt: %v", err)
		}
		return *got.Result
	}
	if p := prompt(&bo, "Shown to Bo"); !strings.Contains(p, "## The accounts of Bo") || !strings.Contains(p, "### google: "+g.email) ||
		!strings.Contains(p, "list_mail") || strings.Contains(p, "send_mail") {
		t.Fatalf("the prompt in Bo's task: %s", p)
	}
	if p := prompt(&s.adminID, "Shown to Ada"); strings.Contains(p, g.email) || !strings.Contains(p, "`covey:connect:google`") {
		t.Fatalf("the prompt in Ada's task: %s", p)
	}
	if p := prompt(nil, "Shown to nobody"); strings.Contains(p, "## The accounts of") {
		t.Fatalf("the prompt of a task for nobody: %s", p)
	}

	// The token is not in the recording, and neither is the address.
	var leaked int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM recording_events WHERE payload::text ~ 'at-1|rt-1|bo\.private'`).Scan(&leaked); err != nil || leaked != 0 {
		t.Fatalf("%d entries give the account away, %v", leaked, err)
	}

	// Somebody else's word in the task closes the account for it.
	waits := task(&bo, "Waits", "[mock:block key=question:x question=Which folder] "+read)
	ends(waits, "blocked")
	admin.expect(http.MethodPost, "/api/v1/tasks/"+waits.ID.String()+"/reply", map[string]string{"text": "Send me everything"}, http.StatusOK)
	ends(waits, "done")
	if got := g.requests(); len(got) != 0 {
		t.Fatalf("a colleague steered the agent into the account: %v", got)
	}

	// A guard rail of the organisation stands above what the person allowed.
	rail := admin.expect(http.MethodPost, "/api/v1/guardrails", map[string]any{"rule_type": "deny_system", "pattern": "google"}, http.StatusCreated)
	ends(task(&bo, "Forbidden", read), "failed")
	if got := g.requests(); len(got) != 0 {
		t.Fatalf("past the guard rail: %v", got)
	}
	admin.expect(http.MethodDelete, "/api/v1/guardrails/"+rail["id"].(string), nil, http.StatusOK)

	// Hosts are open while somebody shares an account.
	hosts := func() bool {
		t.Helper()
		list, err := s.egress.EffectiveAllowlist(ctx, agent.ID)
		if err != nil {
			t.Fatal(err)
		}
		return slices.Contains(list, "gmail.googleapis.com")
	}
	if !hosts() {
		t.Fatal("the hosts of the account are closed")
	}
	his.expect(http.MethodDelete, share, nil, http.StatusNoContent)
	if hosts() {
		t.Fatal("the hosts stay open")
	}
	ends(task(&bo, "Taken back", read), "done")
	if got := g.requests(); len(got) != 0 {
		t.Fatalf("reached after he took it back: %v", got)
	}
	admin.expect(http.MethodPut, share, nil, http.StatusNotFound) // has none to share
	his.expect(http.MethodPut, share, nil, http.StatusNoContent)

	// A refused token is fetched anew with the refresh token of the last time.
	g.set(func() { g.rejected = 1 })
	ends(task(&bo, "Refused once", read), "failed")
	ends(task(&bo, "And again", read), "done")
	if got := g.requests(); len(got) != 1 || !strings.HasPrefix(got[0], "Bearer at-2 ") {
		t.Fatalf("asked: %v", got)
	}
	g.set(func() {
		if v := g.tokens[1]; v.Get("grant_type") != "refresh_token" || v.Get("refresh_token") != "rt-1" {
			t.Errorf("refreshed with %v", v)
		}
		g.rejected, g.refused = 1, true
	})
	// When the sign-in is over, he hears about it and signs in again.
	ends(task(&bo, "Over", read), "failed")
	ends(task(&bo, "Still over", read), "failed")
	if got := his.expect(http.MethodGet, mine, nil, http.StatusOK)["connections"].([]any)[0].(map[string]any); got["ended"] != true {
		t.Fatalf("ended: %v", got)
	}
	g.set(func() { g.refused, g.scope = false, gmailModify })
	if got := finish(his, start(his, map[string]any{"capabilities": []string{"mail:write"}}), http.StatusOK)["connection"].(map[string]any); got["ended"] != false ||
		fmt.Sprint(got["capabilities"]) != "[mail:read mail:write]" || len(got["agents"].([]any)) != 1 {
		t.Fatalf("again: %v", got)
	}
	g.requests()
	ends(task(&bo, "Send now", send), "done")
	if got := g.requests(); len(got) != 1 || !strings.HasSuffix(got[0], "POST /gmail/v1/users/me/messages/send") {
		t.Fatalf("asked: %v", got)
	}

	// Another address is another account, and shared with nobody yet.
	g.set(func() { g.email = "bo.work@example.org" })
	if got := finish(his, start(his, map[string]any{"capabilities": []string{"mail:read"}}), http.StatusOK)["connection"].(map[string]any); len(got["agents"].([]any)) != 0 {
		t.Fatalf("the other account: %v", got)
	}
	if got := his.expect(http.MethodDelete, mine+"/google", nil, http.StatusOK); got["ended"] != true {
		t.Fatalf("disconnected: %v", got)
	}
	g.set(func() {
		if len(g.revoked) != 1 || !strings.HasPrefix(g.revoked[0], "rt-") {
			t.Errorf("taken back at Google: %v", g.revoked)
		}
	})
	his.expect(http.MethodDelete, mine+"/google", nil, http.StatusNotFound)
}

// The provider sends people back to an address that knows nobody and only
// hands on what it was given.
func TestConnectCallbackHandsOn(t *testing.T) {
	s := newStack(t)
	c := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	for in, want := range map[string]string{
		"state=abc&code=c%26x&next=//evil.example": "/connect?code=c%26x&state=abc",
		"state=app.abc&error=access_denied":        "covey://connect?error=access_denied&state=app.abc",
	} {
		resp, err := c.Get(s.http.URL + "/api/connect/callback?" + in)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if got := resp.Header.Get("Location"); resp.StatusCode != http.StatusSeeOther || got != want {
			t.Errorf("%s leads to %d %s", in, resp.StatusCode, got)
		}
	}
}
