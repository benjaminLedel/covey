package integration

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/google/uuid"

	"covey/internal/accounts"
	"covey/internal/httpapi"
)

// The operator's statistics: figures and names across organisations, nothing
// from a task, and personal workspaces only as one sum (#1053).
func TestPlatformStatistics(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := s.pool.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodGet, "/api/v1/platform/statistics", nil, http.StatusNotFound)
	if err := accounts.New(s.pool).SetPlatformRole(ctx, "admin@test.local", accounts.RoleSystemAdmin); err != nil {
		t.Fatal(err)
	}

	var account uuid.UUID
	if err := s.pool.QueryRow(ctx, "SELECT id FROM accounts WHERE email='admin@test.local'").Scan(&account); err != nil {
		t.Fatal(err)
	}
	var personal uuid.UUID // every account has one
	if err := s.pool.QueryRow(ctx, "UPDATE organizations SET name='Private name' WHERE personal_account_id=$1 RETURNING id", account).Scan(&personal); err != nil {
		t.Fatal(err)
	}
	agent, err := s.registry.Create(ctx, s.orgID, "stats", "Stats", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	private, err := s.registry.Create(ctx, personal, "private", "Private agent", "mock", nil)
	if err != nil {
		t.Fatal(err)
	}
	task := func(org, agent uuid.UUID, title, state, errText string) uuid.UUID {
		id := uuid.New()
		exec(`INSERT INTO backlog_tasks (id, org_id, agent_id, title, body, origin, state, error, created_at, updated_at)
			VALUES ($1,$2,$3,$4,'secret body','heartbeat',$5,NULLIF($6,''),now()-interval '2 days',now()-interval '2 days')`,
			id, org, agent, title, state, errText)
		return id
	}
	looked, acted := task(s.orgID, agent.ID, "secret title", "done", ""), task(s.orgID, agent.ID, "secret title", "done", "")
	for id, actions := range map[uuid.UUID][]string{looked: {"gitlab:list_issues", "covey:wiki_append"}, acted: {"gitlab:list_issues", "gitlab:comment_internal"}} {
		for _, a := range actions {
			exec(`INSERT INTO recording_events (org_id, agent_id, task_id, kind, payload) VALUES ($1,$2,$3,'action',jsonb_build_object('action',$4::text))`,
				s.orgID, agent.ID, id, a)
		}
	}
	task(s.orgID, agent.ID, "secret title", "failed", "secret error: No space left on device")
	task(s.orgID, agent.ID, "secret title", "blocked", "")
	task(personal, private.ID, "secret title", "failed", "secret error")
	for _, c := range []struct {
		agent, task uuid.UUID
		usd         float64
	}{{agent.ID, looked, 1}, {agent.ID, looked, 1}, {agent.ID, acted, 2}, {private.ID, uuid.New(), 3}} {
		exec("INSERT INTO cost_entries (agent_id, task_id, usd, input_tokens, cache_read_tokens) VALUES ($1,$2,$3,10,90)", c.agent, c.task, c.usd)
	}

	resp := admin.do(http.MethodGet, "/api/v1/platform/statistics?days=30", nil)
	defer resp.Body.Close()
	var raw json.RawMessage
	if err := json.NewDecoder(resp.Body).Decode(&raw); err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("status %d, %v", resp.StatusCode, err)
	}
	for _, private := range []string{"secret", "Private"} {
		if strings.Contains(string(raw), private) {
			t.Fatalf("the page carries %q: %s", private, raw)
		}
	}
	var got httpapi.PlatformStats
	if err := json.Unmarshal(raw, &got); err != nil {
		t.Fatal(err)
	}
	if len(got.Orgs) != 2 || got.Orgs[0].USD != 4 || got.Orgs[0].Runs != 2 || got.Orgs[0].Tokens != 300 || !got.Orgs[1].Personal || got.Orgs[1].USD != 3 {
		t.Fatalf("usage: %+v", got.Orgs)
	}
	if len(got.Agents) != 1 || got.Agents[0].Name != "Stats" {
		t.Fatalf("agents: %+v", got.Agents)
	}
	if got.Heartbeats != (httpapi.StatsHeartbeat{Runs: 2, Looked: 1}) {
		t.Fatalf("heartbeats: %+v", got.Heartbeats)
	}
	if len(got.Failures) != 1 || got.Failures[0] != (httpapi.StatsFailure{Cause: "disk", Count: 1, Agents: 1}) {
		t.Fatalf("failures: %+v", got.Failures)
	}
	if len(got.Waiting) != 1 || got.Waiting[0].Agent != "Stats" || got.Storage.DatabaseBytes == 0 {
		t.Fatalf("waiting %+v, storage %+v", got.Waiting, got.Storage)
	}
}
