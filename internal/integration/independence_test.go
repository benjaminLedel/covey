package integration

import (
	"context"
	"net/http"
	"strings"
	"testing"
	"time"

	"covey/internal/backlog"
)

// How independently an agent works (#1060): the setting reaches the prompt of
// the next run, widens nothing, and the profile counts the questions.
func TestIndependenceReachesTheRunAndWidensNothing(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	agent := s.newSupportAgent("selbst")
	base := "/api/v1/agents/" + agent.ID.String()
	const head = "## How independently you work"

	if _, p := laufLassen(t, s, agent, "Prompt zeigen", "[mock:prompt]"); strings.Contains(p, head) {
		t.Fatal("the default changes the prompt")
	}
	admin.expect(http.MethodPatch, base+"/independence", map[string]any{"independence": "carry"}, http.StatusOK)
	if _, p := laufLassen(t, s, agent, "Prompt zeigen", "[mock:prompt]"); !strings.Contains(p, head) || !strings.Contains(p, "You carry the work through") {
		t.Fatal("the setting did not reach the run")
	}

	// At the highest level a gated action still waits for a person.
	admin.expect(http.MethodPost, "/api/v1/guardrails", map[string]any{
		"scope_level": "global", "rule_type": "require_approval", "pattern": "covey:create_agent", "enabled": true}, http.StatusCreated)
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md": "Du bist ein Test-Agent.", "ACCESS.md": "- system: covey scope: agents:write"}, nil); err != nil {
		t.Fatal(err)
	}
	gated, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Einstellen",
		`[mock:action covey/create_agent {"display_name":"Neu","slug":"neu","runtime":"mock"}]`, "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "the approval is asked for", 40*time.Second, func() bool {
		var n int
		_ = s.pool.QueryRow(ctx, `SELECT count(*) FROM approvals WHERE task_id=$1 AND status='pending'`, gated.ID).Scan(&n)
		return n == 1
	})
	var made int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM agents WHERE slug='neu'`).Scan(&made); err != nil || made != 0 {
		t.Fatalf("made without the approval: %d %v", made, err)
	}
}

func TestQuestionsOfAnAgentAreCounted(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	agent := s.newSupportAgent("fragend")
	if err := s.registry.SetKilled(ctx, agent.ID, true); err != nil {
		t.Fatal(err)
	}
	// A question answered, one still open, one asked long ago; a wait that an
	// event ended and one for an approval are none.
	for _, c := range []struct{ key, next, age string }{
		{"q:1", "answered by a@example.org", "1 day"}, {"q:2", "", "1 day"}, {"q:3", "", "40 days"},
		{"mail:1", "correlated event: mail:1", "1 day"}, {"approval:1", "", "1 day"},
	} {
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Frage "+c.key, "", "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		state := backlog.StateBlocked
		if c.next != "" {
			state = backlog.StateDone
		}
		if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state=$2, correlation_key=$3 WHERE id=$1`, task.ID, state, c.key); err != nil {
			t.Fatal(err)
		}
		if _, err := s.pool.Exec(ctx, `INSERT INTO task_transitions (task_id, from_state, to_state, note, created_at)
			VALUES ($1,'in_progress','blocked','blocked: Which branch?', now()-$2::interval)`, task.ID, c.age); err != nil {
			t.Fatal(err)
		}
		if c.next != "" {
			if _, err := s.pool.Exec(ctx, `INSERT INTO task_transitions (task_id, from_state, to_state, note)
				VALUES ($1,'blocked','open',$2)`, task.ID, c.next); err != nil {
				t.Fatal(err)
			}
		}
	}
	got := admin.expect(http.MethodGet, "/api/v1/agents/"+agent.ID.String(), nil, http.StatusOK)
	if got["asked_30d"] != float64(2) {
		t.Fatalf("asked %v, want 2", got["asked_30d"])
	}
}
