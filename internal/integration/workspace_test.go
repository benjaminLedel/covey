package integration

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"math"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/claudeapi"
	"covey/internal/egress"
	"covey/internal/identity"
	"covey/internal/llm"
	"covey/internal/orchestrator"
	"covey/internal/settings"
	"covey/internal/workspace"
)

// Personal workspaces (#948).

const platformKey = "sk-ant-api03-test-platform"
const sharedSubscription = "sk-ant-oat01-test-shared"

func workspaceOf(t *testing.T, s *stack, email string) (org uuid.UUID) {
	t.Helper()
	if err := s.pool.QueryRow(context.Background(), `SELECT o.id FROM organizations o
		JOIN accounts a ON a.id=o.personal_account_id WHERE a.email=$1`, email).Scan(&org); err != nil {
		t.Fatal(err)
	}
	return org
}

// enter signs somebody in and moves them to their workspace.
func enter(t *testing.T, s *stack, email, password string) (*apiClient, uuid.UUID) {
	t.Helper()
	c := login(t, s, email, password)
	org := workspaceOf(t, s, email)
	c.expect(http.MethodPost, "/api/v1/auth/switch-org", map[string]string{"org_id": org.String()}, http.StatusOK)
	return c, org
}

// operator makes the stack's admin the one who runs the installation.
func operator(t *testing.T, s *stack) {
	t.Helper()
	if _, err := s.pool.Exec(context.Background(), `UPDATE accounts SET platform_role='system_admin' WHERE email='admin@test.local'`); err != nil {
		t.Fatal(err)
	}
}

func open(t *testing.T, s *stack, limit string) {
	t.Helper()
	ctx := context.Background()
	if err := s.settings.SetSecret(ctx, settings.PersonalAPIKey, platformKey, nil); err != nil {
		t.Fatal(err)
	}
	if err := s.settings.Set(ctx, settings.PersonalLimit, limit, nil); err != nil {
		t.Fatal(err)
	}
}

// Whoever signs in has a workspace with one assistant in it, once, and starts
// in the company as before; next time where they were last.
func TestEverybodyHasAWorkspace(t *testing.T) {
	s := newStack(t)
	operator(t, s)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	if me := admin.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK); me["OrgID"] != s.orgID.String() || me["Personal"] == true {
		t.Fatalf("the first sign-in starts in the company: %v", me)
	}
	login(t, s, "admin@test.local", "admin-passwort")
	var n int
	if err := s.pool.QueryRow(context.Background(), `SELECT count(*) FROM organizations WHERE personal_account_id IS NOT NULL`).Scan(&n); err != nil || n != 1 {
		t.Fatalf("%d workspaces after two sign-ins, %v", n, err)
	}
	mine, org := enter(t, s, "admin@test.local", "admin-passwort")
	list := mine.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)
	if len(list) != 1 || list[0]["hired_at"] == nil || list[0]["runtime"] != agents.DefaultRuntime {
		t.Fatalf("one assistant, at work: %v", list)
	}
	again := login(t, s, "admin@test.local", "admin-passwort")
	if me := again.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK); me["OrgID"] != org.String() || me["Personal"] != true {
		t.Fatalf("the next sign-in starts where the last one was: %v", me)
	}
	// The operator's list of organisations is not one of people.
	if orgs := mine.expectList(http.MethodGet, "/api/v1/platform/orgs", nil, http.StatusOK); len(orgs) != 1 {
		t.Fatalf("a workspace among the organisations: %v", orgs)
	}

	// Switched off, it is gone from sight, and the session goes on in the company.
	if err := s.settings.Set(context.Background(), settings.PersonalWorkspaces, settings.Off, nil); err != nil {
		t.Fatal(err)
	}
	if me := again.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK); me["OrgID"] != s.orgID.String() {
		t.Fatalf("switched off, the company again: %v", me)
	}
	if seats := again.expectList(http.MethodGet, "/api/v1/auth/memberships", nil, http.StatusOK); len(seats) != 1 {
		t.Fatalf("switched off, one membership: %v", seats)
	}
}

// Three agents, one engine, and none of an organisation's settings.
func TestAWorkspaceStaysSimple(t *testing.T) {
	s := newStack(t)
	c, _ := enter(t, s, "admin@test.local", "admin-passwort")
	first := c.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)[0]["id"].(string)
	for _, slug := range []string{"zwei", "drei"} {
		a := c.expect(http.MethodPost, "/api/v1/agents", map[string]string{"slug": slug, "display_name": slug, "runtime": "mock"}, http.StatusCreated)
		if a["runtime"] != agents.DefaultRuntime {
			t.Fatalf("the engine is the workspace's: %v", a["runtime"])
		}
	}
	c.expect(http.MethodPost, "/api/v1/agents", map[string]string{"slug": "vier", "display_name": "Vier"}, http.StatusConflict)

	id := "/api/v1/agents/" + first
	c.expect(http.MethodPut, id+"/config", map[string]any{"files": map[string]string{"SOUL.md": "# Ich"}}, http.StatusOK)
	c.expect(http.MethodPut, "/api/v1/secrets/github_token", map[string]string{"value": "x"}, http.StatusOK)
	for _, r := range [][2]string{
		{http.MethodPatch, id + "/runtime"}, {http.MethodPatch, id + "/services"}, {http.MethodPatch, id + "/sandbox-image"},
		{http.MethodPatch, id + "/runner-tags"}, {http.MethodPost, "/api/v1/users"}, {http.MethodPost, "/api/v1/departments"},
		{http.MethodPost, "/api/v1/runtimes"}, {http.MethodPost, "/api/v1/runners"},
	} {
		resp := c.do(r[0], r[1], map[string]any{})
		resp.Body.Close()
		if resp.StatusCode != http.StatusForbidden && resp.StatusCode != http.StatusNotFound && resp.StatusCode != http.StatusMethodNotAllowed {
			t.Errorf("%s %s in a workspace: HTTP %d", r[0], r[1], resp.StatusCode)
		}
	}
}

type fakeProvider struct {
	*httptest.Server
	mu   sync.Mutex
	seen []http.Header
}

func newFakeProvider(t *testing.T) *fakeProvider {
	f := &fakeProvider{}
	f.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		f.seen = append(f.seen, r.Header.Clone())
		f.mu.Unlock()
		raw, _ := io.ReadAll(r.Body)
		if strings.HasSuffix(r.URL.Path, "count_tokens") {
			_, _ = io.WriteString(w, `{"input_tokens":12}`)
			return
		}
		if strings.Contains(string(raw), `"stream":true`) {
			w.Header().Set("Content-Type", "text/event-stream")
			_, _ = io.WriteString(w, "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"model\":\"claude-opus-5-6\",\"usage\":{\"input_tokens\":1000000,\"output_tokens\":1}}}\n\n"+
				"event: message_delta\ndata: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":100000}}\n\n"+
				"event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n")
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"model":"claude-opus-5-6","content":[{"type":"text","text":"ja"}],"usage":{"input_tokens":1000000,"output_tokens":0}}`)
	}))
	t.Cleanup(f.Close)
	return f
}

// The gateway: the platform's key stays on this side, only an agent at work
// gets through, what comes back is booked, and at the limit it ends.
func TestWorkspaceModelGateway(t *testing.T) {
	t.Run("api key", func(t *testing.T) { testWorkspaceGateway(t, false) })
	t.Run("shared subscription", func(t *testing.T) { testWorkspaceGateway(t, true) })
}

func testWorkspaceGateway(t *testing.T, shared bool) {
	model := newFakeProvider(t)
	old := claudeapi.BaseURL
	claudeapi.BaseURL = model.URL
	t.Cleanup(func() { claudeapi.BaseURL = old })

	s := newStack(t)
	operator(t, s)
	ctx := context.Background()
	c, org := enter(t, s, "admin@test.local", "admin-passwort")
	agent := uuid.MustParse(c.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)[0]["id"].(string))
	s.ohneLaeufe(agent)
	status := func(id uuid.UUID, st string) {
		t.Helper()
		if _, err := s.pool.Exec(ctx, `UPDATE agents SET status=$2 WHERE id=$1`, id, st); err != nil {
			t.Fatal(err)
		}
	}
	token := func(id uuid.UUID, audience string) string {
		t.Helper()
		tok, err := s.srv.Identity.IssueAgentToken(ctx, id, identity.Scope{Audience: audience}, time.Minute)
		if err != nil {
			t.Fatal(err)
		}
		return tok.Value
	}
	call := func(tok, path, body string) (int, string) {
		t.Helper()
		req, _ := http.NewRequest(http.MethodPost, s.http.URL+workspace.GatewayPath+path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+tok)
		req.Header.Set("Anthropic-Version", "2023-06-01")
		req.Header.Set("Anthropic-Beta", "engine-feature")
		req.Header.Set("Cookie", "covey_session=x")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		raw, _ := io.ReadAll(resp.Body)
		return resp.StatusCode, string(raw)
	}
	const ask = `{"model":"claude-opus-5-6","max_tokens":10,"messages":[]}`
	const asks = `{"model":"claude-opus-5-6","max_tokens":10,"stream":true,"messages":[]}`
	tok := token(agent, workspace.Audience)
	status(agent, "working")

	// Nobody has released an amount.
	if code, body := call(tok, "/v1/messages", ask); code != http.StatusForbidden || !strings.Contains(body, workspace.ExhaustedText) {
		t.Fatalf("a limit of nothing: HTTP %d %s", code, body)
	}
	if shared {
		set(t, s, c, map[string]string{
			settings.PersonalAccess:             settings.AccessSharedSubscription,
			settings.PersonalSharedSubscription: sharedSubscription, settings.PersonalLimit: "9",
		})
	} else {
		open(t, s, "9")
	}

	for name, try := range map[string][3]string{
		"another audience": {token(agent, "daemon"), "/v1/messages", ask},
		"no token":         {"", "/v1/messages", ask},
		"another endpoint": {tok, "/v1/files", ask},
		"an unknown model": {tok, "/v1/messages", `{"model":"claude-opus-9","messages":[]}`},
		"fast mode":        {tok, "/v1/messages", `{"model":"claude-opus-5-5","speed":"fast","messages":[]}`},
		"code execution":   {tok, "/v1/messages", `{"model":"claude-opus-5-6","tools":[{"type":"code_execution_20250825"}],"messages":[]}`},
	} {
		if code, body := call(try[0], try[1], try[2]); code < 400 || code >= 500 {
			t.Errorf("%s: HTTP %d %s", name, code, body)
		}
	}
	// A company's agent has its company's access.
	other := s.newSupportAgent("firma")
	s.ohneLaeufe(other.ID)
	status(other.ID, "working")
	if code, _ := call(token(other.ID, workspace.Audience), "/v1/messages", ask); code != http.StatusForbidden {
		t.Errorf("an agent of a company: HTTP %d", code)
	}
	status(agent, agents.StatusSleeping)
	if code, _ := call(tok, "/v1/messages", ask); code != http.StatusUnauthorized {
		t.Errorf("an agent that is not at work: HTTP %d", code)
	}
	if len(model.seen) != 0 {
		t.Fatalf("%d refused calls reached the provider", len(model.seen))
	}

	status(agent, "working")
	if code, body := call(tok, "/v1/messages/count_tokens", ask); code != http.StatusOK || !strings.Contains(body, "12") {
		t.Fatalf("counting: HTTP %d %s", code, body)
	}
	if code, body := call(tok, "/v1/messages", ask); code != http.StatusOK || !strings.Contains(body, `"ja"`) {
		t.Fatalf("a call: HTTP %d %s", code, body)
	}
	if code, body := call(tok, "/v1/messages", asks); code != http.StatusOK || !strings.HasSuffix(body, "{\"type\":\"message_stop\"}\n\n") {
		t.Fatalf("a stream: HTTP %d %s", code, body)
	}
	key, bearer, beta := platformKey, "", "engine-feature"
	if shared {
		key, bearer, beta = "", "Bearer "+sharedSubscription, "oauth-2025-04-20,engine-feature"
	}
	for _, h := range model.seen {
		if h.Get("X-Api-Key") != key || h.Get("Authorization") != bearer || h.Get("Cookie") != "" || h.Get("Anthropic-Beta") != beta {
			t.Fatalf("what the provider gets: %v", h)
		}
	}
	// When the engine reports the same usage at the end of the run the
	// gateway has already counted it, including on a shared subscription.
	_, access, err := s.workspaces.AllowanceAndAccess(ctx, org)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.workspaces.RunCost(ctx, org, agent, access.Route, workspace.Usage{USD: 10}); err != nil {
		t.Fatal(err)
	}
	// 4 for the first, 4 + 2 for the second.
	got := c.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK)
	if math.Abs(got["spent_usd"].(float64)-10) > 1e-6 || got["open"] != false {
		t.Fatalf("what was booked: %v", got)
	}
	if code, body := call(tok, "/v1/messages", ask); code != http.StatusForbidden || !strings.Contains(body, workspace.ExhaustedText) {
		t.Fatalf("over the limit: HTTP %d %s", code, body)
	}

	// The operator raises it for this one.
	c.expect(http.MethodPatch, "/api/v1/platform/workspaces/"+org.String(), map[string]any{"limit_usd": 20}, http.StatusOK)
	if code, _ := call(tok, "/v1/messages", ask); code != http.StatusOK {
		t.Fatalf("raised: HTTP %d", code)
	}
	list := c.expectList(http.MethodGet, "/api/v1/platform/workspaces", nil, http.StatusOK)
	if len(list) != 1 || list[0]["limit_usd"] != float64(20) || list[0]["agents"] != float64(1) {
		t.Fatalf("the operator's list: %v", list)
	}
}

type capturing struct {
	orchestrator.SandboxProvider
	mu   sync.Mutex
	envs []map[string]string
}

func (c *capturing) Start(ctx context.Context, spec orchestrator.SandboxSpec) (orchestrator.Sandbox, error) {
	c.mu.Lock()
	c.envs = append(c.envs, spec.Env)
	c.mu.Unlock()
	return c.SandboxProvider.Start(ctx, spec)
}

// An agent of a workspace waits while nothing is released, and its sandbox is
// pointed at the gateway once something is.
func TestWorkspaceSandboxGoesThroughTheGateway(t *testing.T) {
	cap := &capturing{}
	s := newStackWith(t, stackOpts{provider: func(home string, log *slog.Logger) orchestrator.SandboxProvider {
		cap.SandboxProvider = &inprocProvider{homeBase: home, log: log}
		return cap
	}})
	c, _ := enter(t, s, "admin@test.local", "admin-passwort")
	agent := c.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)[0]["id"].(string)
	c.expect(http.MethodPost, "/api/v1/agents/"+agent+"/tasks", map[string]any{"title": "Etwas"}, http.StatusCreated)
	starts := func() []map[string]string {
		cap.mu.Lock()
		defer cap.mu.Unlock()
		return cap.envs
	}
	time.Sleep(1200 * time.Millisecond)
	if n := len(starts()); n != 0 {
		t.Fatalf("%d sandboxes without an allowance", n)
	}
	open(t, s, "5")
	for end := time.Now().Add(8 * time.Second); len(starts()) == 0 && time.Now().Before(end); {
		time.Sleep(50 * time.Millisecond)
	}
	envs := starts()
	if len(envs) == 0 {
		t.Fatal("the task was not taken up once the allowance was open")
	}
	if got := envs[0][workspace.EngineURLEnv]; !strings.HasPrefix(got, "http://") || !strings.HasSuffix(got, workspace.GatewayPath) {
		t.Fatalf("the engine's address: %q", got)
	}
	raw, _ := json.Marshal(envs)
	if strings.Contains(string(raw), platformKey) {
		t.Fatal("the platform's key is in the sandbox")
	}
}

func set(t *testing.T, s *stack, op *apiClient, values map[string]string) {
	t.Helper()
	for k, v := range values {
		op.expect(http.MethodPut, "/api/v1/platform/settings/"+k, map[string]string{"value": v}, http.StatusOK)
	}
}

// Another service behind the gateway (#952): it gets its own token and the one
// model the operator named, and is counted at the price they entered.
func TestWorkspaceOnAnotherService(t *testing.T) {
	var mu sync.Mutex
	var bodies []map[string]any
	var auth []string
	service := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var b map[string]any
		_ = json.NewDecoder(r.Body).Decode(&b)
		mu.Lock()
		bodies = append(bodies, b)
		auth = append(auth, r.Header.Get("Authorization")+"|"+r.Header.Get("X-Api-Key"))
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"model":"something-else","content":[{"type":"text","text":"ja"}],"usage":{"input_tokens":1000000,"output_tokens":100000}}`)
	}))
	t.Cleanup(service.Close)

	s := newStack(t)
	operator(t, s)
	ctx := context.Background()
	c, org := enter(t, s, "admin@test.local", "admin-passwort")
	agent := uuid.MustParse(c.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)[0]["id"].(string))
	s.ohneLaeufe(agent)
	connected := func() bool {
		return c.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK)["connected"].(bool)
	}
	set(t, s, c, map[string]string{
		settings.PersonalLimit: "50", settings.PersonalAccess: settings.AccessEndpoint,
		settings.PersonalEndpointURL: service.URL + "/v1/", settings.PersonalEndpointModel: "gemma",
		settings.PersonalEndpointToken: "service-token", settings.PersonalEndpointPriceIn: "2",
	})
	if connected() {
		t.Fatal("without a price no limit holds")
	}
	set(t, s, c, map[string]string{settings.PersonalEndpointPriceOut: "10"})
	if !connected() {
		t.Fatal("the service is not connected")
	}
	if _, err := s.pool.Exec(ctx, `UPDATE agents SET status='working' WHERE id=$1`, agent); err != nil {
		t.Fatal(err)
	}
	tok, err := s.srv.Identity.IssueAgentToken(ctx, agent, identity.Scope{Audience: workspace.Audience}, time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	req, _ := http.NewRequest(http.MethodPost, s.http.URL+workspace.GatewayPath+"/v1/messages",
		strings.NewReader(`{"model":"claude-opus-9","max_tokens":10,"messages":[{"role":"user","content":"a < b"}]}`))
	req.Header.Set("Authorization", "Bearer "+tok.Value)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("HTTP %d", resp.StatusCode)
	}
	// The control plane's own calls take the same way.
	p, err := s.workspaces.Provider(ctx, org)
	if err != nil {
		t.Fatal(err)
	}
	if out, err := p.Complete(ctx, llm.Request{Tier: llm.TierFast, MaxTokens: 10, Effort: "low", Messages: []llm.Message{{Role: "user", Content: "?"}}}); err != nil || out != "ja" {
		t.Fatalf("%q, %v", out, err)
	}
	mu.Lock()
	defer mu.Unlock()
	if len(bodies) != 2 {
		t.Fatalf("%d calls", len(bodies))
	}
	for i, b := range bodies {
		if b["model"] != "gemma" || auth[i] != "Bearer service-token|" || b["output_config"] != nil {
			t.Errorf("call %d: %v %q", i, b, auth[i])
		}
	}
	// 2 for a million in and 1 for a hundred thousand out, twice.
	got := c.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK)
	if math.Abs(got["spent_usd"].(float64)-6) > 1e-6 {
		t.Fatalf("booked: %v", got["spent_usd"])
	}
}

// A private subscription opens the workspace of whoever stored it
// and nobody else's, and its runs count against the limit (#952).
func TestWorkspaceOnASubscription(t *testing.T) {
	cap := &capturing{}
	s := newStackWith(t, stackOpts{provider: func(home string, log *slog.Logger) orchestrator.SandboxProvider {
		cap.SandboxProvider = &inprocProvider{homeBase: home, log: log}
		return cap
	}})
	operator(t, s)
	ctx := context.Background()
	s.mitglied(t, "ada@test.local", "Ada", "controlling", "ada-passwort-123")
	ada, adas := enter(t, s, "ada@test.local", "ada-passwort-123")
	op, own := enter(t, s, "admin@test.local", "admin-passwort")
	const token = "sk-ant-oat01-test"

	put := "/api/v1/platform/settings/"
	op.expect(http.MethodPut, put+settings.PersonalAPIKey, map[string]string{"value": token}, http.StatusBadRequest)
	op.expect(http.MethodPut, put+settings.PersonalSubscription, map[string]string{"value": platformKey}, http.StatusBadRequest)
	op.expect(http.MethodPut, put+settings.PersonalAccess, map[string]string{"value": "codex"}, http.StatusBadRequest)
	op.expect(http.MethodPut, put+settings.PersonalEndpointURL, map[string]string{"value": "models.example.org"}, http.StatusBadRequest)
	set(t, s, op, map[string]string{
		settings.PersonalSubscription: token, settings.PersonalAccess: settings.AccessSubscription, settings.PersonalLimit: "5",
	})

	if got := ada.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK); got["open"] != false || got["connected"] != false {
		t.Fatalf("somebody else works on the subscription: %v", got)
	}
	if _, ok, err := s.workspaces.Access(ctx, adas); ok || err != nil {
		t.Fatalf("access of somebody else: %v %v", ok, err)
	}
	if got := op.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK); got["open"] != true {
		t.Fatalf("its owner: %v", got)
	}

	agent := op.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)[0]["id"].(string)
	op.expect(http.MethodPost, "/api/v1/agents/"+agent+"/tasks", map[string]any{"title": "Etwas"}, http.StatusCreated)
	var envs []map[string]string
	for end := time.Now().Add(8 * time.Second); len(envs) == 0 && time.Now().Before(end); time.Sleep(50 * time.Millisecond) {
		cap.mu.Lock()
		envs = append(envs[:0], cap.envs...)
		cap.mu.Unlock()
	}
	if len(envs) == 0 {
		t.Fatal("the task was not taken up")
	}
	if at, there := envs[0][workspace.EngineURLEnv]; there {
		t.Fatalf("the engine is pointed at %q", at)
	}

	id := uuid.MustParse(agent)
	before, access, err := s.workspaces.AllowanceAndAccess(ctx, own)
	if err != nil {
		t.Fatal(err)
	}
	// The phase started on a direct subscription. It still owes its usage
	// when the operator switches to the shared one before the report.
	set(t, s, op, map[string]string{
		settings.PersonalAccess: settings.AccessSharedSubscription, settings.PersonalSharedSubscription: sharedSubscription,
	})
	if usd, err := s.workspaces.RunCost(ctx, own, id, access.Route, workspace.Usage{Model: "claude-opus-5-6", USD: 2}); err != nil || usd != 2 {
		t.Fatalf("%v %v", usd, err)
	}
	after, _ := s.workspaces.Allowance(ctx, own)
	if math.Abs(after.SpentUSD-before.SpentUSD-2) > 1e-6 {
		t.Fatalf("the run was not booked: %v, %v", before, after)
	}
}

// Switching modes cannot publish an existing private token. Only a separate
// credential opens another person's workspace, and it stays on the server.
func TestWorkspaceSharedSubscription(t *testing.T) {
	model := newFakeProvider(t)
	old := claudeapi.BaseURL
	claudeapi.BaseURL = model.URL
	t.Cleanup(func() { claudeapi.BaseURL = old })
	cap := &capturing{}
	s := newStackWith(t, stackOpts{provider: func(home string, log *slog.Logger) orchestrator.SandboxProvider {
		cap.SandboxProvider = &inprocProvider{homeBase: home, log: log}
		return cap
	}})
	operator(t, s)
	ctx := context.Background()
	s.mitglied(t, "ada@test.local", "Ada", "controlling", "ada-passwort-123")
	ada, org := enter(t, s, "ada@test.local", "ada-passwort-123")
	op, own := enter(t, s, "admin@test.local", "admin-passwort")
	const private = "sk-ant-oat01-test-personal"
	const path = "/api/v1/platform/settings/" + settings.PersonalSharedSubscription
	ada.expect(http.MethodPut, path, map[string]string{"value": sharedSubscription}, http.StatusNotFound)
	op.expect(http.MethodPut, path, map[string]string{"value": platformKey}, http.StatusBadRequest)
	set(t, s, op, map[string]string{
		settings.PersonalSubscription: private, settings.PersonalAccess: settings.AccessSharedSubscription,
		settings.PersonalLimit: "20", settings.PersonalTotal: "8",
	})
	check := func(id uuid.UUID, want bool, spent float64) {
		t.Helper()
		if a, err := s.workspaces.Allowance(ctx, id); err != nil || a.Open() != want || a.SpentUSD != spent {
			t.Fatalf("allowance: %+v, %v (want open=%t, spent=%v)", a, err, want, spent)
		}
	}
	check(own, false, 0)
	check(org, false, 0)
	set(t, s, op, map[string]string{settings.PersonalSharedSubscription: " " + sharedSubscription + " "})
	check(own, true, 0)
	check(org, true, 0)
	if _, ok, err := s.workspaces.Access(ctx, s.orgID); err != nil || ok {
		t.Fatalf("company on a workspace subscription: %t, %v", ok, err)
	}
	all := op.expectList(http.MethodGet, "/api/v1/platform/settings", nil, http.StatusOK)
	if !slices.ContainsFunc(all, func(e map[string]any) bool {
		return e["key"] == settings.PersonalSharedSubscription && e["secret"] == true && e["set"] == true && e["value"] == ""
	}) {
		t.Fatal("the shared subscription must be a write-only secret")
	}

	// The non-owner's agent can start with the gateway, never with either token.
	agent := ada.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)[0]["id"].(string)
	ada.expect(http.MethodPost, "/api/v1/agents/"+agent+"/tasks", map[string]any{"title": "Etwas"}, http.StatusCreated)
	var env map[string]string
	for end := time.Now().Add(8 * time.Second); env == nil && time.Now().Before(end); time.Sleep(50 * time.Millisecond) {
		cap.mu.Lock()
		if len(cap.envs) > 0 {
			env = cap.envs[0]
		}
		cap.mu.Unlock()
	}
	raw, _ := json.Marshal(env)
	if !strings.HasSuffix(env[workspace.EngineURLEnv], workspace.GatewayPath) || strings.Contains(string(raw), "sk-ant-") {
		t.Fatal("the sandbox must use the gateway without a platform credential")
	}
	p, err := s.workspaces.Provider(ctx, org)
	if err != nil {
		t.Fatal(err)
	}
	req := llm.Request{Tier: llm.TierFast, MaxTokens: 10, Messages: []llm.Message{{Role: "user", Content: "?"}}}
	if out, err := p.Complete(ctx, req); err != nil || out != "ja" {
		t.Fatalf("control plane call: %q, %v", out, err)
	}
	check(org, true, 4)
	check(own, true, 0)
	const rotated = "sk-ant-oat01-rotated"
	set(t, s, op, map[string]string{settings.PersonalSharedSubscription: rotated})
	if _, err := p.Complete(ctx, req); !errors.Is(err, llm.ErrNoCredential) {
		t.Fatalf("a held provider kept its old token: %v", err)
	}
	owner, err := s.workspaces.Provider(ctx, own)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := owner.Complete(ctx, req); err != nil {
		t.Fatal(err)
	}
	// Each workspace used four. Both stop at the installation's limit of
	// eight, before either reaches its own limit of twenty.
	check(org, false, 4)
	check(own, false, 4)
	model.mu.Lock()
	seen := slices.Clone(model.seen)
	model.mu.Unlock()
	if len(seen) != 2 || seen[0].Get("Authorization") != "Bearer "+sharedSubscription ||
		seen[1].Get("Authorization") != "Bearer "+rotated || seen[0].Get("X-Api-Key") != "" || seen[1].Get("X-Api-Key") != "" {
		t.Fatal("the two workspaces did not use the expected shared tokens")
	}
	set(t, s, op, map[string]string{settings.PersonalTotal: "", settings.PersonalSharedSubscription: ""})
	check(own, false, 4)
	check(org, false, 4)
	set(t, s, op, map[string]string{settings.PersonalAccess: settings.AccessSubscription})
	check(own, true, 4)
	check(org, false, 4)
	if _, err := owner.Complete(ctx, req); !errors.Is(err, llm.ErrNoCredential) {
		t.Fatalf("a held provider survived the return to personal access: %v", err)
	}
	if got, ok, err := s.workspaces.Access(ctx, own); err != nil || !ok || got.Key != private {
		t.Fatal("changing or removing the shared token altered the operator's personal token")
	}
}

// Looking in: with a reason, to read, for an hour, and known to the owner.
func TestLookingIntoAWorkspace(t *testing.T) {
	s := newStack(t)
	operator(t, s)
	ctx := context.Background()
	s.mitglied(t, "ada@test.local", "Ada", "controlling", "ada-passwort-123")
	ada, org := enter(t, s, "ada@test.local", "ada-passwort-123")
	op := login(t, s, "admin@test.local", "admin-passwort")
	look := "/api/v1/platform/workspaces/" + org.String() + "/inspection"
	to := map[string]string{"org_id": org.String()}

	ada.expect(http.MethodPost, look, map[string]string{"reason": "weil ich es möchte"}, http.StatusNotFound)
	op.expect(http.MethodPost, "/api/v1/auth/switch-org", to, http.StatusNotFound)
	op.expect(http.MethodPost, look, map[string]string{"reason": "kurz"}, http.StatusBadRequest)
	op.expect(http.MethodPost, look, map[string]string{"reason": "Verdacht auf Missbrauch"}, http.StatusCreated)
	op.expect(http.MethodPost, "/api/v1/auth/switch-org", to, http.StatusOK)

	list := op.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)
	if len(list) != 1 {
		t.Fatalf("the look shows the agents: %v", list)
	}
	op.expect(http.MethodPost, "/api/v1/agents/"+list[0]["id"].(string)+"/messages", map[string]string{"text": "Hallo"}, http.StatusForbidden)
	op.expect(http.MethodPost, "/api/v1/auth/api-keys", map[string]string{"name": "x"}, http.StatusForbidden)

	got := ada.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK)
	looks := got["inspections"].([]any)
	if len(looks) != 1 || looks[0].(map[string]any)["reason"] != "Verdacht auf Missbrauch" {
		t.Fatalf("the owner sees it: %v", got)
	}
	var told int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM notifications n JOIN accounts a ON a.id=n.account_id
		WHERE a.email='ada@test.local' AND n.kind='break_glass'`).Scan(&told); err != nil || told != 1 {
		t.Fatalf("the owner is told: %d %v", told, err)
	}

	// The hour is over: the session has nothing there any more.
	if _, err := s.pool.Exec(ctx, `UPDATE humans SET expires_at=now()-interval '1 second' WHERE expires_at IS NOT NULL`); err != nil {
		t.Fatal(err)
	}
	op.expect(http.MethodGet, "/api/v1/agents", nil, http.StatusConflict)
	if err := s.workspaces.Sweep(ctx); err != nil {
		t.Fatal(err)
	}
	if me := op.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK); me["OrgID"] != s.orgID.String() {
		t.Fatalf("back in the company: %v", me)
	}
}

// An account that is deleted takes its workspace with it.
func TestDeletingAnAccountDeletesItsWorkspace(t *testing.T) {
	s := newStack(t)
	operator(t, s)
	s.mitglied(t, "ada@test.local", "Ada", "controlling", "ada-passwort-123")
	login(t, s, "ada@test.local", "ada-passwort-123")
	org := workspaceOf(t, s, "ada@test.local")
	op := login(t, s, "admin@test.local", "admin-passwort")
	var id string
	if err := s.pool.QueryRow(context.Background(), `SELECT id::text FROM accounts WHERE email='ada@test.local'`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	op.expect(http.MethodDelete, "/api/v1/platform/accounts/"+id, nil, http.StatusOK)
	var n int
	if err := s.pool.QueryRow(context.Background(), `SELECT count(*) FROM organizations WHERE id=$1`, org).Scan(&n); err != nil || n != 0 {
		t.Fatalf("%d left, %v", n, err)
	}
}

// A workspace runs on the platform's hosts for somebody who has no business in
// their network: its agent reaches the internet, and neither the sandbox nor a
// connection test an internal address.
func TestAWorkspaceReachesOnlyTheInternet(t *testing.T) {
	s := newStack(t)
	mine, org := enter(t, s, "admin@test.local", "admin-passwort")
	ctx := context.Background()
	var agent uuid.UUID
	if err := s.pool.QueryRow(ctx, `SELECT id FROM agents WHERE org_id=$1 LIMIT 1`, org).Scan(&agent); err != nil {
		t.Fatal(err)
	}
	list, err := s.egress.EffectiveAllowlist(ctx, agent)
	if err != nil || !slices.Equal(list, []string{egress.MatchAll, egress.PublicOnly}) {
		t.Fatalf("allowlist %v, %v", list, err)
	}
	mine.expect(http.MethodPatch, "/api/v1/targets/jira", map[string]any{"enabled": true}, http.StatusOK)
	for k, v := range map[string]string{"jira_url": "http://10.255.255.1", "jira_token": "ada@example.org:dummy"} {
		if err := s.secrets.Put(ctx, org, k, v); err != nil {
			t.Fatal(err)
		}
	}
	out := mine.expect(http.MethodPost, "/api/v1/targets/jira/probe", nil, http.StatusOK)
	if msg, _ := out["error"].(string); !strings.Contains(msg, "destination refused") {
		t.Fatalf("a connection into the internal network was not refused: %v", out)
	}
}

// The assistant writes first, once, and not before it may work (#950).
func TestTheAssistantWritesFirst(t *testing.T) {
	s := newStack(t)
	c, org := enter(t, s, "admin@test.local", "admin-passwort")
	said := func() (n int, text string, meta map[string]string) {
		t.Helper()
		if err := s.pool.QueryRow(context.Background(), `SELECT count(*), COALESCE(max(text),''), COALESCE((array_agg(meta))[1],'{}')
			FROM conversation_messages WHERE org_id=$1 AND author_kind='agent'`, org).Scan(&n, &text, &meta); err != nil {
			t.Fatal(err)
		}
		return
	}
	if n, _, _ := said(); n != 0 {
		t.Fatal("it asks, and nobody could answer: the limit is 0")
	}
	open(t, s, "5")
	for range 2 {
		c.expectList(http.MethodGet, "/api/v1/auth/memberships", nil, http.StatusOK)
	}
	n, text, meta := said()
	name := c.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK)[0]["display_name"].(string)
	if n != 1 || !strings.Contains(text, name) || meta["suggestions"] == "" {
		t.Fatalf("%d messages, %q, %v", n, text, meta)
	}
	// What it proposes in the conversation, the person may accept here.
	if resp := c.do(http.MethodPost, "/api/v1/improvements/"+uuid.NewString()+"/decide", map[string]any{"decision": "reject"}); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("deciding on a proposal: HTTP %d", resp.StatusCode)
	}

	// A workspace somebody has already written in is not greeted.
	if _, err := s.pool.Exec(context.Background(), `UPDATE conversation_messages SET author_kind='human' WHERE org_id=$1`, org); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(context.Background(), `UPDATE organizations SET personal_welcomed_at=NULL WHERE id=$1`, org); err != nil {
		t.Fatal(err)
	}
	c.expectList(http.MethodGet, "/api/v1/auth/memberships", nil, http.StatusOK)
	if n, _, _ := said(); n != 0 {
		t.Fatal("greeted in the middle of a conversation")
	}
}
