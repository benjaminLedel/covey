package integration

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
	"covey/internal/llm"
)

// TestAgentPutsSomethingOff (#956): an agent comes back to something later with
// covey/follow_up. Until then the task lies still and does not count as work;
// a person can move it, start it at once and see what the agent refused.
func TestAgentPutsSomethingOff(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	agent := s.newSupportAgent("waiter")

	// The same title as the task it comes from: the same work, later.
	task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Ask the supplier",
		`[mock:action covey/follow_up {"title":"Ask the supplier","body":"Did they answer?","at":"2d"}] [mock:result asked]`, "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "the run is over", 20*time.Second, func() bool { return s.taskState(task.ID) == backlog.StateDone })
	child := childOf(t, s, agent.ID, task.ID)
	if child.Origin != "follow_up:waiter" || child.NotBefore == nil ||
		time.Until(*child.NotBefore) < 47*time.Hour || time.Until(*child.NotBefore) > 49*time.Hour {
		t.Fatalf("follow-up %q, not before %v", child.Origin, child.NotBefore)
	}

	// It is no work yet, for the tick as little as for a run that takes the
	// next task.
	if open, err := s.backlog.HasOpen(ctx, agent.ID); err != nil || open {
		t.Fatalf("a task that was put off counts as work: %v %v", open, err)
	}
	next, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Something else", "[mock:result done]", "manual", 9)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "the other task", 20*time.Second, func() bool { return s.taskState(next.ID) == backlog.StateDone })
	if got := s.taskState(child.ID); got != backlog.StateOpen {
		t.Fatalf("it was started before its time: %s", got)
	}

	path := "/api/v1/tasks/" + child.ID.String() + "/put-off"
	later := time.Now().Add(72 * time.Hour).UTC().Truncate(time.Second)
	if got := admin.expect(http.MethodPost, path, map[string]any{"until": later}, http.StatusOK); !strings.HasPrefix(got["not_before"].(string), later.Format("2006-01-02T")) {
		t.Fatalf("moved to %v, want %v", got["not_before"], later)
	}
	admin.expect(http.MethodPost, path, map[string]any{"until": time.Now().Add(-time.Hour)}, http.StatusBadRequest)
	admin.expect(http.MethodPost, path, map[string]any{"until": nil}, http.StatusOK)
	waitFor(t, "started at once", 20*time.Second, func() bool { return s.taskState(child.ID) == backlog.StateDone })
	admin.expect(http.MethodPost, path, map[string]any{"until": later}, http.StatusConflict)
}

// TestFollowUpReportsWhereItCameFrom: the result reaches the conversation the
// first task was asked in, and one thing is not put off for ever.
func TestFollowUpReportsWhereItCameFrom(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("waiter")
	parent, err := s.backlog.Create(ctx, s.orgID, agent.ID, "First", "[mock:result ok]", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "first", 20*time.Second, func() bool { return s.taskState(parent.ID) == backlog.StateDone })
	var conversation string
	if err := s.pool.QueryRow(ctx, `INSERT INTO conversations (id, org_id, kind, title) VALUES (gen_random_uuid(), $1, 'group', 'x') RETURNING id`, s.orgID).Scan(&conversation); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET conversation_id=$2, chat_answer=true WHERE id=$1`, parent.ID, conversation); err != nil {
		t.Fatal(err)
	}
	at := time.Now().Add(time.Hour)
	last := parent.ID
	for range 20 {
		child, err := s.backlog.CreateChild(ctx, last, backlog.ChildSpec{Title: "Again", Origin: "follow_up:waiter", NotBefore: &at})
		if err != nil {
			t.Fatal(err)
		}
		if child.ConversationID == nil || child.ConversationID.String() != conversation || child.ChatAnswer {
			t.Fatalf("conversation %v, chat answer %v", child.ConversationID, child.ChatAnswer)
		}
		last = child.ID
	}
	if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET not_before=NULL,
		title='The last', body='[mock:action covey/follow_up {"title":"Once more","body":"x","at":"2d"}] [mock:result over]' WHERE id=$1`, last); err != nil {
		t.Fatal(err)
	}
	s.orch.EnsureRunning(agent.ID)
	waitFor(t, "the last one", 20*time.Second, func() bool {
		return s.taskState(last) != backlog.StateOpen && s.taskState(last) != backlog.StateInProgress
	})
	if got, _ := s.backlog.Get(ctx, last); got.Error == nil || !strings.Contains(*got.Error, "put off 20 times") {
		t.Fatalf("a 21st time: %s, %v", got.State, got.Error)
	}
	if n, err := s.backlog.CountChildren(ctx, last); err != nil || n != 0 {
		t.Fatalf("put off a 21st time: %d %v", n, err)
	}
}

// TestAChatMessageForLater: "look again in two days at nine" becomes a task for
// then, at nine where the person is, with a word in the chat and no run now. A
// moment nobody can read starts the task at once instead of losing it.
func TestAChatMessageForLater(t *testing.T) {
	s := newStack(t)
	agent := s.newSupportAgent("waiter")
	zone, err := time.LoadLocation("Asia/Tokyo")
	if err != nil {
		t.Fatal(err)
	}
	day := time.Now().In(zone).AddDate(0, 0, 2)
	want := time.Date(day.Year(), day.Month(), day.Day(), 9, 0, 0, 0, zone)
	model := &laterModel{at: want.Format("2006-01-02T15:04")}
	s.srv.OrgLLM = func(context.Context, uuid.UUID) (llm.Provider, error) { return model, nil }
	c := login(t, s, "admin@test.local", "admin-passwort")
	c.expect(http.MethodPatch, "/api/v1/org/chat-triage", map[string]any{"mode": "on"}, http.StatusOK)
	say := func(text string) {
		t.Helper()
		body, _ := json.Marshal(map[string]string{"text": text})
		req, _ := http.NewRequest(http.MethodPost, c.base+"/api/v1/agents/"+agent.ID.String()+"/messages", bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Covey-Zone", "tz:Asia/Tokyo")
		resp, err := c.http.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		if resp.StatusCode != http.StatusAccepted {
			t.Fatalf("HTTP %d", resp.StatusCode)
		}
	}
	tasks := func() []backlog.Task {
		l, err := s.backlog.ListByAgent(context.Background(), agent.ID, false)
		if err != nil {
			t.Fatal(err)
		}
		return l
	}
	say("Look again in two days at nine")
	waitFor(t, "the task", 20*time.Second, func() bool { return len(tasks()) == 1 })
	got := tasks()[0]
	if got.NotBefore == nil || !got.NotBefore.Equal(want) || got.State != backlog.StateOpen || got.ConversationID == nil {
		t.Fatalf("%s, not before %v, want %v", got.State, got.NotBefore, want)
	}
	if !strings.Contains(got.Body, "+09:00), the person's time") {
		t.Fatalf("the run is not told the person's clock:\n%s", got.Body)
	}

	model.set("some day")
	say("And some day, look at the other one")
	waitFor(t, "a second task", 20*time.Second, func() bool { return len(tasks()) == 2 })
	for _, x := range tasks() {
		if x.ID != got.ID && x.NotBefore != nil {
			t.Fatalf("not before %v", x.NotBefore)
		}
	}
}

type laterModel struct {
	mu sync.Mutex
	at string
}

func (m *laterModel) set(at string) { m.mu.Lock(); m.at = at; m.mu.Unlock() }
func (*laterModel) Name() string    { return "test" }
func (m *laterModel) Complete(_ context.Context, req llm.Request) (string, error) {
	if !strings.Contains(req.System, "triage step") {
		return "[]", nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	return `{"action":"task","title":"Look again ` + m.at + `","body":"[mock:result looked]","at":"` + m.at + `","text":"Will do."}`, nil
}
