package integration

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"

	"github.com/google/uuid"

	"covey/internal/chat"
)

// questionEntry is an inbox row as far as the question tests read it.
type questionEntry struct {
	Type    string `json:"type"`
	ID      string `json:"id"`
	TaskID  string `json:"task_id"`
	Title   string `json:"title"`
	Status  string `json:"status"`
	AgentID string `json:"agent_id"`
	// CanDecide: whether the seat may discard the task behind the question.
	CanDecide *bool `json:"can_decide"`
	Question  *struct {
		TaskID    string `json:"task_id"`
		TaskTitle string `json:"task_title"`
		Text      string `json:"text"`
		AskedAt   string `json:"asked_at"`
	} `json:"question"`
}

type questionPage struct {
	Items   []questionEntry `json:"items"`
	Total   int             `json:"total"`
	Pending int             `json:"pending"`
}

func getQuestions(t *testing.T, c *apiClient, query string) questionPage {
	t.Helper()
	resp := c.do(http.MethodGet, "/api/v1/inbox"+query, nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /inbox%s: HTTP %d", query, resp.StatusCode)
	}
	var page questionPage
	if err := json.NewDecoder(resp.Body).Decode(&page); err != nil {
		t.Fatal(err)
	}
	return page
}

func (p questionPage) count(id uuid.UUID) (questions, others int) {
	for _, e := range p.Items {
		if e.ID == id.String() || e.TaskID == id.String() {
			if e.Type == "question" {
				questions++
			} else {
				others++
			}
		}
	}
	return
}

// TestTheInboxCarriesTheAgentsOpenQuestions is #797: a task parked on a
// question stands in the inbox of whoever may answer it — the person whose
// conversation it reports to, the agent's supervisor, the manage roles —
// and of nobody else; answering it takes it out; a task parked on a
// guard-rail approval stands there once, as the approval.
func TestTheInboxCarriesTheAgentsOpenQuestions(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("fragt-nach")
	s.ohneLaeufe(agent.ID)
	admin := login(t, s, "admin@test.local", "admin-passwort")

	creatorID := s.mitglied(t, "cre@test.local", "Cre", "auditor", "cre-passwort")
	supID := s.mitglied(t, "sup@test.local", "Sup", "security", "sup-passwort")
	s.mitglied(t, "oth@test.local", "Oth", "auditor", "oth-passwort")
	creator := login(t, s, "cre@test.local", "cre-passwort")
	sup := login(t, s, "sup@test.local", "sup-passwort")
	oth := login(t, s, "oth@test.local", "oth-passwort")
	if _, err := s.pool.Exec(ctx, `UPDATE agents SET supervisor_id=$2 WHERE id=$1`, agent.ID, supID); err != nil {
		t.Fatal(err)
	}

	// The task came from the creator's direct conversation with the agent.
	conv, err := s.srv.Chat.Direct(ctx, s.orgID, chat.Agent(agent.ID), chat.Human(creatorID), nil)
	if err != nil {
		t.Fatal(err)
	}
	park := func(title, key, question string) uuid.UUID {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, title, "", "chat:cre@test.local", 0)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state='in_progress', conversation_id=$2 WHERE id=$1`,
			task.ID, conv); err != nil {
			t.Fatal(err)
		}
		if _, err := s.backlog.Block(ctx, task.ID, key, "sess-1", question); err != nil {
			t.Fatal(err)
		}
		return task.ID
	}
	frage := park("Globex-Rechnung prüfen", "q-1", "May I refund the 5000 EUR to Globex?")

	for name, c := range map[string]*apiClient{"creator": creator, "supervisor": sup, "admin": admin} {
		page := getQuestions(t, c, "?status=open")
		if q, _ := page.count(frage); q != 1 || page.Pending != 1 || page.Total != 1 {
			t.Fatalf("%s: want the question once, counted as pending: %+v", name, page)
		}
		e := page.Items[0]
		if e.Status != "pending" || e.AgentID != agent.ID.String() || e.Title != "Globex-Rechnung prüfen" ||
			e.Question == nil || e.Question.Text != "May I refund the 5000 EUR to Globex?" ||
			e.Question.TaskTitle != "Globex-Rechnung prüfen" || e.Question.AskedAt == "" {
			t.Fatalf("%s: the entry: %+v %+v", name, e, e.Question)
		}
	}
	if page := getQuestions(t, oth, ""); page.Total != 0 || page.Pending != 0 {
		t.Fatalf("a member who may not answer it must not see it: %+v", page)
	}
	if g := getQuestions(t, admin, "?type=question"); g.Total != 1 || g.Items[0].Type != "question" {
		t.Fatalf("filtered by type: %+v", g)
	}

	// Parked on a guard rail's approval: there once, as the approval — both
	// when the agent waits on the approval's key and when only the approval
	// names the task.
	perKey := park("Ticket 7 beantworten", "", "Waiting for the approval of the reply.")
	appr, err := s.obs.CreateApproval(ctx, s.orgID, agent.ID, &perKey, "zammad:reply_external", "guardrail", map[string]any{"ticket": 7})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET correlation_key=$2 WHERE id=$1`, perKey, "approval:"+appr.ID.String()); err != nil {
		t.Fatal(err)
	}
	perTask := park("Ticket 8 beantworten", "zammad:8", "Waiting for the approval.")
	if _, err := s.obs.CreateApproval(ctx, s.orgID, agent.ID, &perTask, "zammad:reply_external", "guardrail", map[string]any{"ticket": 8}); err != nil {
		t.Fatal(err)
	}
	page := getQuestions(t, admin, "?status=open&limit=50")
	for _, id := range []uuid.UUID{perKey, perTask} {
		if q, o := page.count(id); q != 0 || o != 1 {
			t.Fatalf("a task parked on an approval stands once, as the approval: questions=%d others=%d %+v", q, o, page.Items)
		}
	}
	if page.Pending != 3 {
		t.Fatalf("pending = %d, want the question and the two approvals", page.Pending)
	}
	// Urgent: what makes an agent wait comes first, the oldest on top.
	if page.Items[0].ID != frage.String() {
		t.Fatalf("the oldest wait first: %+v", page.Items)
	}

	// Discarding (#891) is said per seat, and what is said is what the route does.
	if q := getQuestions(t, creator, "?type=question"); q.Total != 1 || q.Items[0].CanDecide == nil || *q.Items[0].CanDecide {
		t.Fatalf("a member answers the question but may not discard its task: %+v", q)
	}
	creator.expect(http.MethodPost, "/api/v1/tasks/"+frage.String()+"/cancel", nil, http.StatusForbidden)
	weg := park("Obsolete", "", "Still needed?")
	for _, e := range getQuestions(t, admin, "?type=question").Items {
		if e.CanDecide == nil || !*e.CanDecide {
			t.Fatalf("the admin may discard: %+v", e)
		}
	}
	admin.expect(http.MethodPost, "/api/v1/tasks/"+weg.String()+"/cancel", nil, http.StatusOK)
	if q := getQuestions(t, admin, "?type=question"); q.Total != 1 || q.Items[0].ID != frage.String() {
		t.Fatalf("a discarded question must leave the inbox: %+v", q)
	}

	// Answered, the question leaves the inbox.
	creator.expect(http.MethodPost, "/api/v1/tasks/"+frage.String()+"/reply",
		map[string]any{"text": "Yes, refund it."}, http.StatusOK)
	if page := getQuestions(t, creator, "?type=question"); page.Total != 0 || page.Pending != 0 {
		t.Fatalf("an answered question must leave the inbox: %+v", page)
	}
	if page := getQuestions(t, creator, "?status=open"); page.Pending != 2 {
		t.Fatalf("pending = %d after the answer, want the two approvals", page.Pending)
	}
}
