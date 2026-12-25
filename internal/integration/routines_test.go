package integration

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
	"covey/internal/guardrails"
	"covey/internal/llm"
)

func (s *stack) routines(t *testing.T, agentID uuid.UUID) []backlog.Routine {
	t.Helper()
	l, err := s.backlog.Routines(context.Background(), agentID)
	if err != nil {
		t.Fatal(err)
	}
	return l
}

func (s *stack) routineTasks(t *testing.T, agentID uuid.UUID) []backlog.Task {
	t.Helper()
	all, err := s.backlog.ListByAgent(context.Background(), agentID, true)
	if err != nil {
		t.Fatal(err)
	}
	var out []backlog.Task
	for _, x := range all {
		if strings.HasPrefix(x.Origin, "routine:") {
			out = append(out, x)
		}
	}
	return out
}

// TestAgentRepeatsSomething (#957): an agent sets something recurring up itself,
// it runs when its time comes and not beside its own last run, and agent and
// person can end it.
func TestAgentRepeatsSomething(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	agent := s.newSupportAgent("regular")
	run := func(title, body string) backlog.Task {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, title, body, "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitFor(t, title, 20*time.Second, func() bool {
			st := s.taskState(task.ID)
			return st != backlog.StateOpen && st != backlog.StateInProgress
		})
		got, err := s.backlog.Get(ctx, task.ID)
		if err != nil {
			t.Fatal(err)
		}
		return got
	}

	run("Set it up", `[mock:action covey/repeat {"title":"Look at the queue","body":"[mock:result looked]","every":"2h"}] [mock:result set up]`)
	list := s.routines(t, agent.ID)
	if len(list) != 1 || list[0].Rhythm != "2h" || time.Until(list[0].NextAt) < 119*time.Minute || list[0].CreatedBy != "agent:regular" {
		t.Fatalf("%+v", list)
	}
	if n := len(s.routineTasks(t, agent.ID)); n != 0 {
		t.Fatalf("it ran at once: %d", n)
	}
	// The same title changes it.
	run("Change it", `[mock:action covey/repeat {"title":"look at the queue","body":"[mock:result looked]","every":"day 09:00"}] [mock:result changed]`)
	if list = s.routines(t, agent.ID); len(list) != 1 || list[0].Rhythm != "day 09:00" {
		t.Fatalf("%+v", list)
	}
	if got := run("Too often", `[mock:action covey/repeat {"title":"x","every":"1m"}] [mock:result ok]`); got.Error == nil || !strings.Contains(*got.Error, "at least 15 minutes") {
		t.Fatalf("every minute: %s, %v", got.State, got.Error)
	}

	// Its time comes: one run, and the next time is set.
	due := func() {
		t.Helper()
		if _, err := s.pool.Exec(ctx, `UPDATE agent_routines SET next_at=now() - interval '3 days' WHERE agent_id=$1`, agent.ID); err != nil {
			t.Fatal(err)
		}
	}
	due()
	waitFor(t, "the run", 20*time.Second, func() bool {
		l := s.routineTasks(t, agent.ID)
		return len(l) == 1 && l[0].State == backlog.StateDone
	})
	if list = s.routines(t, agent.ID); !list[0].NextAt.After(time.Now()) || list[0].LastFiredAt == nil {
		t.Fatalf("%+v", list[0])
	}

	// A run that is still open: no second one beside it.
	if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state='blocked' WHERE origin LIKE 'routine:%' AND agent_id=$1`, agent.ID); err != nil {
		t.Fatal(err)
	}
	path := "/api/v1/agents/" + agent.ID.String() + "/routines"
	one := path + "/" + list[0].ID.String()
	admin.expect(http.MethodPost, one+"/run", nil, http.StatusConflict)
	due()
	waitFor(t, "the next time", 20*time.Second, func() bool { return s.routines(t, agent.ID)[0].NextAt.After(time.Now()) })
	if n := len(s.routineTasks(t, agent.ID)); n != 1 {
		t.Fatalf("%d runs beside each other", n)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state='done' WHERE origin LIKE 'routine:%' AND agent_id=$1`, agent.ID); err != nil {
		t.Fatal(err)
	}

	// A person sees it, runs it now and ends it.
	if l := admin.expectList(http.MethodGet, path, nil, http.StatusOK); len(l) != 1 || l[0]["parts"].(map[string]any)["clock"] != "09:00" {
		t.Fatalf("%v", l)
	}
	admin.expect(http.MethodPost, one+"/run", nil, http.StatusCreated)
	waitFor(t, "run by hand", 20*time.Second, func() bool {
		l := s.routineTasks(t, agent.ID)
		return len(l) == 2 && l[0].State == backlog.StateDone && l[1].State == backlog.StateDone
	})
	if resp := admin.do(http.MethodDelete, one, nil); resp.StatusCode != http.StatusNoContent {
		t.Fatalf("end: HTTP %d", resp.StatusCode)
	}
	if resp := admin.do(http.MethodDelete, one, nil); resp.StatusCode != http.StatusNotFound {
		t.Fatalf("end again: HTTP %d", resp.StatusCode)
	}

	// The agent ends its own.
	run("Again", `[mock:action covey/repeat {"title":"Second","every":"2h"}] [mock:result ok]`)
	if got := run("End the wrong one", `[mock:action covey/stop_repeating {"title":"Third"}] [mock:result ok]`); got.Error == nil || !strings.Contains(*got.Error, "Second") {
		t.Fatalf("%s, %v", got.State, got.Error)
	}
	run("End it", `[mock:action covey/stop_repeating {"title":"second"}] [mock:result ok]`)
	if l := s.routines(t, agent.ID); len(l) != 0 {
		t.Fatalf("%+v", l)
	}

	// Whoever may not create tasks may not repeat any.
	if _, err := s.rails.Create(ctx, guardrails.Rule{OrgID: s.orgID, ScopeLevel: "global", RuleType: guardrails.RuleDenyAction, Pattern: "covey:create_task", Enabled: true}); err != nil {
		t.Fatal(err)
	}
	run("Forbidden", `[mock:action covey/repeat {"title":"Fourth","every":"2h"}] [mock:result ok]`)
	if l := s.routines(t, agent.ID); len(l) != 0 {
		t.Fatalf("the guard rail did not hold: %+v", l)
	}
}

// TestAChatMessageThatRepeats: "every Monday" is set up at once, on the clock of
// the person, belongs to the conversation, and a run with nothing to tell says
// nothing there.
func TestAChatMessageThatRepeats(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("regular")
	model := &repeatModel{}
	s.srv.OrgLLM = func(context.Context, uuid.UUID) (llm.Provider, error) { return model, nil }
	c := login(t, s, "admin@test.local", "admin-passwort")
	c.expect(http.MethodPatch, "/api/v1/org/chat-triage", map[string]any{"mode": "on"}, http.StatusOK)
	body, _ := json.Marshal(map[string]string{"text": "Send me the numbers every Monday"})
	req, _ := http.NewRequest(http.MethodPost, c.base+"/api/v1/agents/"+agent.ID.String()+"/messages", bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Covey-Zone", "tz:Asia/Tokyo")
	resp, err := c.http.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	waitFor(t, "it is set up", 20*time.Second, func() bool { return len(s.routines(t, agent.ID)) == 1 })
	r := s.routines(t, agent.ID)[0]
	tokyo, _ := time.LoadLocation("Asia/Tokyo")
	at := r.NextAt.In(tokyo)
	if at.Weekday() != time.Monday || at.Hour() != 9 || r.ConversationID == nil || !strings.Contains(r.Body, "Send me the numbers every Monday") {
		t.Fatalf("%v, %+v", at, r)
	}
	said := func(text string) int {
		var n int
		if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM conversation_messages WHERE conversation_id=$1 AND author_kind='agent' AND text LIKE '%' || $2 || '%'`,
			r.ConversationID, text).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	waitFor(t, "the word in the chat", 10*time.Second, func() bool { return said("From Monday on") == 1 })
	if n := len(s.routineTasks(t, agent.ID)); n != 0 {
		t.Fatalf("it ran at once: %d", n)
	}

	fire := func(result string, runs int) {
		t.Helper()
		if _, err := s.pool.Exec(ctx, `UPDATE agent_routines SET next_at=now(), body='[mock:result '||$2||']' WHERE id=$1`, r.ID, result); err != nil {
			t.Fatal(err)
		}
		waitFor(t, "run "+result, 20*time.Second, func() bool {
			l := s.routineTasks(t, agent.ID)
			for _, x := range l {
				if x.State != backlog.StateDone {
					return false
				}
			}
			return len(l) == runs
		})
	}
	fire("Nothing new.", 1)
	s.srv.Nacherzaehlen(ctx)
	fire("Twelve orders", 2)
	s.srv.Nacherzaehlen(ctx)
	waitFor(t, "the second run is told", 20*time.Second, func() bool { return said("Twelve orders") == 1 })
	var told int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM conversation_messages WHERE conversation_id=$1 AND author_kind='agent'`, r.ConversationID).Scan(&told); err != nil {
		t.Fatal(err)
	}
	// The word that it is set up, and the second run.
	if n := said("othing new"); n != 0 || told != 2 {
		t.Fatalf("a run with nothing to tell said so: %d, %d messages", n, told)
	}
}

type repeatModel struct{}

func (*repeatModel) Name() string { return "test" }
func (*repeatModel) Complete(_ context.Context, req llm.Request) (string, error) {
	if strings.Contains(req.System, "triage step") {
		return `{"action":"task","title":"Send the numbers","body":"Send them","every":"mon 09:00","text":"From Monday on, at nine."}`, nil
	}
	if isSuggesting(req) {
		return "[]", nil
	}
	return "Twelve orders", nil
}
