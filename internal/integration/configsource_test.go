package integration

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/backlog"
	"covey/internal/configsource"
	"covey/internal/orgconfig"
)

const managedRepo = "https://git.example.org/acme/covey-config"

// managed is orgRepo with the line that closes the interface.
func managed(repository string) map[string]string {
	repo := map[string]string{}
	for k, v := range orgRepo {
		repo[k] = v
	}
	repo["covey.yaml"] += "managed_by: " + repository + "\n"
	return repo
}

// A closed configuration: what an apply writes, nobody else writes. The writes
// are recorded from a real apply, so a route the directory learns to use later
// is asked here without anybody having to think of it.
func TestConfigSourceClosesWhatAnApplyWrites(t *testing.T) {
	s := newStack(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPut, "/api/v1/secrets/zammad_token", map[string]string{"value": "a-test-value"}, http.StatusOK)

	target, err := url.Parse(s.http.URL)
	if err != nil {
		t.Fatal(err)
	}
	var mu sync.Mutex
	var writes [][2]string
	proxy := httputil.NewSingleHostReverseProxy(target)
	front := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			mu.Lock()
			writes = append(writes, [2]string{r.Method, r.URL.Path})
			mu.Unlock()
		}
		proxy.ServeHTTP(w, r)
	}))
	defer front.Close()

	token, keyID := createKey(t, admin, "config", 0)
	c, err := orgconfig.NewClient(front.URL, token)
	if err != nil {
		t.Fatal(err)
	}
	dir := writeRepo(t, managed(managedRepo))
	first := planOf(t, c, dir, orgconfig.Options{})
	if len(first.Steps) == 0 || !strings.Contains(first.Steps[0].String(), managedRepo) {
		t.Fatalf("closing is not the first step: %v", first.Steps)
	}
	applyPlan(t, first)
	wantNoSteps(t, "after closing", planOf(t, c, dir, orgconfig.Options{}))
	// A second apply with changes and with prune, for the routes that change
	// and remove.
	changed := writeRepo(t, map[string]string{
		"covey.yaml": "kind: covey.org-config\nversion: 1\nmanaged_by: " + managedRepo + "\ndescription: New.\ntargets: []\n" +
			"departments:\n  - name: Support\n    color: \"#000000\"\n    leads: []\nguardrails: []\negress:\n  hosts: []\n  templates:\n    - name: docs\n      hosts: []\nservice_images: []\n",
		"agents/helper/agent.yaml": "display_name: Other\njob_title: X\nsupervisor: \"\"\ndepartment: \"\"\nmax_turns: 3\nbudget_usd: 1\n" +
			"warm_sandbox: false\nrunner_tags: []\nservices: []\nguardrails: []\nsecrets: []\nlibrary_skills: []\nstages:\n  - name: Done\n  - name: New\n    color: red\n",
		"agents/helper/SOUL.md": "# New\n",
	})
	applyPlan(t, planOf(t, c, changed, orgconfig.Options{Prune: true}))

	seen := map[string]bool{}
	for _, wr := range writes {
		// The webhook is a credential, and closing is the lock itself.
		if strings.HasSuffix(wr[1], "/webhook") || strings.HasSuffix(wr[1], "/config-source") || seen[wr[0]+wr[1]] {
			continue
		}
		seen[wr[0]+wr[1]] = true
		resp := admin.do(wr[0], wr[1], map[string]any{})
		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != http.StatusLocked || !strings.Contains(string(body), managedRepo) {
			t.Errorf("%s %s by a person: HTTP %d %s", wr[0], wr[1], resp.StatusCode, body)
		}
	}
	if len(seen) < 20 {
		t.Errorf("only %d writes were recorded", len(seen))
	}

	// Another key is not the key, and cannot open or take over either.
	other := orgClient(t, s, admin)
	p := planOf(t, other, dir, orgconfig.Options{})
	if len(p.Warnings) == 0 || !strings.Contains(p.Warnings[0], "closed to this key") {
		t.Errorf("the plan of another key does not say so: %v", p.Warnings)
	}
	if err := p.Apply(context.Background(), io.Discard); err == nil || !strings.Contains(err.Error(), "423") {
		t.Errorf("another key applied: %v", err)
	}
	otherToken, _ := createKey(t, admin, "third", 0)
	for method, body := range map[string]string{http.MethodPut: `{"repository":"https://elsewhere.example"}`, http.MethodDelete: ""} {
		req, _ := http.NewRequest(method, s.http.URL+"/api/v1/org/config-source", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+otherToken)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusLocked {
			t.Errorf("%s config-source by another key: HTTP %d", method, resp.StatusCode)
		}
	}

	// Rotating the key keeps it the one that applies.
	rotated := admin.expect(http.MethodPost, "/api/v1/auth/api-keys/"+keyID+"/rotate", nil, http.StatusCreated)
	c, err = orgconfig.NewClient(s.http.URL, rotated["token"].(string))
	if err != nil {
		t.Fatal(err)
	}
	applyPlan(t, planOf(t, c, dir, orgconfig.Options{}))

	// Without its key the configuration stays closed, until an org_admin opens it.
	admin.expect(http.MethodDelete, "/api/v1/auth/api-keys/"+rotated["id"].(string), nil, http.StatusOK)
	if src := admin.expect(http.MethodGet, "/api/v1/org/config-source", nil, http.StatusOK); src["managed"] != true || src["key_gone"] != true {
		t.Errorf("after the key is gone: %v", src)
	}
	admin.expect(http.MethodPatch, "/api/v1/org/description", map[string]string{"description": "x"}, http.StatusLocked)
	admin.expect(http.MethodDelete, "/api/v1/org/config-source", nil, http.StatusOK)
	admin.expect(http.MethodPatch, "/api/v1/org/description", map[string]string{"description": "x"}, http.StatusOK)
}

// Running the workforce stays with people: hiring, stopping, work, secrets.
// A proposal is not accepted past the repository, and can be rejected.
func TestConfigSourceLeavesOperationOpen(t *testing.T) {
	s := newStack(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	c := orgClient(t, s, admin)
	applyPlan(t, planOf(t, c, writeRepo(t, managed(managedRepo)), orgconfig.Options{}))
	helper, err := s.registry.GetBySlug(context.Background(), s.orgID, "helper")
	if err != nil {
		t.Fatal(err)
	}
	path := "/api/v1/agents/" + helper.ID.String()
	admin.expect(http.MethodPost, path+"/hire", nil, http.StatusOK)
	admin.expect(http.MethodPost, path+"/kill", nil, http.StatusOK)
	admin.expect(http.MethodPost, path+"/resume", nil, http.StatusOK)
	admin.expect(http.MethodPut, "/api/v1/secrets/zammad_token", map[string]string{"value": "a-test-value"}, http.StatusOK)

	item, err := s.registry.CreateImprovement(context.Background(), agents.ImprovementItem{
		OrgID: s.orgID, AgentID: helper.ID, Kind: agents.KindProposal, Title: "Shorter", Rationale: "why",
		Files: map[string]string{"SOUL.md": "# Shorter\n"},
	})
	if err != nil {
		t.Fatal(err)
	}
	decide := "/api/v1/improvements/" + item.ID.String() + "/decide"
	admin.expect(http.MethodPost, decide, map[string]any{"accept": true}, http.StatusLocked)
	admin.expect(http.MethodPost, decide, map[string]any{"accept": false}, http.StatusOK)
	admin.expect(http.MethodDelete, path, nil, http.StatusOK)
}

// managed_by: "" gives the configuration back, and the export carries the line.
func TestConfigSourceOpensFromTheRepository(t *testing.T) {
	s := newStack(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	c := orgClient(t, s, admin)
	applyPlan(t, planOf(t, c, writeRepo(t, managed(managedRepo)), orgconfig.Options{}))

	out := t.TempDir()
	if _, err := orgconfig.Export(context.Background(), c, out, false); err != nil {
		t.Fatal(err)
	}
	if raw, _ := os.ReadFile(out + "/covey.yaml"); !strings.Contains(string(raw), "managed_by: "+managedRepo) {
		t.Error("the export lost managed_by")
	}
	applyPlan(t, planOf(t, c, writeRepo(t, managed(`""`)), orgconfig.Options{}))
	admin.expect(http.MethodPatch, "/api/v1/org/description", map[string]string{"description": "x"}, http.StatusOK)

	// A person cannot close it: they would lock out themselves and everybody else.
	admin.expect(http.MethodPut, "/api/v1/org/config-source", map[string]string{"repository": managedRepo}, http.StatusForbidden)
}

// An agent that may draft colleagues is refused as well, and learns where the
// change belongs.
func TestConfigSourceIsClosedToAgents(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	_, keyID := createKey(t, admin, "config", 0)
	drafter, err := s.registry.Create(ctx, s.orgID, "people", "People", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, drafter.ID, map[string]string{
		"SOUL.md": "# People", "ACCESS.md": "- system: covey scope: agents:write",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if err := configsource.Close(ctx, s.pool, s.orgID, uuid.MustParse(keyID), managedRepo); err != nil {
		t.Fatal(err)
	}
	for _, action := range []string{
		`covey/create_agent {"display_name":"New","slug":"new-one","runtime":"mock"}`,
		`covey/set_agent_config {"agent":"people","files":{"SOUL.md":"# Other"}}`,
		`covey/enable_target {"system":"zammad"}`,
		`covey/add_egress_host {"agent":"people","host":"www.example.org"}`,
	} {
		task, err := s.backlog.Create(ctx, s.orgID, drafter.ID, "Try", "[mock:action "+action+"]", "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitFor(t, "task ended", 30*time.Second, func() bool {
			st := s.taskState(task.ID)
			return st == backlog.StateDone || st == backlog.StateFailed
		})
		got, err := s.backlog.Get(ctx, task.ID)
		if err != nil {
			t.Fatal(err)
		}
		answer := ""
		if got.Error != nil {
			answer += *got.Error
		}
		if got.Result != nil {
			answer += *got.Result
		}
		if !strings.Contains(answer, managedRepo) {
			t.Errorf("%s was not refused with the repository: %s", action, answer)
		}
	}
	if _, err := s.registry.GetBySlug(ctx, s.orgID, "new-one"); err == nil {
		t.Error("the agent was created")
	}
}
