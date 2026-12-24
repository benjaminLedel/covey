package integration

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/google/uuid"

	"covey/internal/backlog"
	"covey/internal/llm"
)

// frageModell decides by what the new message says, and keeps its prompts.
type frageModell struct {
	mu      sync.Mutex
	prompts []string
}

func (m *frageModell) Name() string { return "test" }

func (m *frageModell) Complete(_ context.Context, req llm.Request) (string, error) {
	if isSuggesting(req) {
		return "[]", nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	p := req.Messages[0].Content
	m.prompts = append(m.prompts, p)
	_, neu, _ := strings.Cut(p, "The new message:\n")
	switch {
	case strings.Contains(neu, "Unterschied"):
		return `{"action":"answer","text":"A5 ist ein halbes Blatt.","suggestions":["Lieber größer","A5"]}`, nil
	case strings.Contains(neu, "nebenbei"):
		return `{"action":"task","title":"Visitenkarten prüfen","body":"…","text":"Mach ich."}`, nil
	case strings.Contains(neu, "kaputt"):
		return "", errors.New("no model today")
	}
	k := kurzeKennung.FindStringSubmatch(p)
	return `{"action":"note","task":"` + k[1] + `","text":"PARAPHRASE","reply":"Danke dir."}`, nil
}

// TestUnderAQuestionTheTriageDecides is #902: under an open question a plain
// message was always taken for its answer. With the triage on, a question
// back is answered and other work is a task of its own, the parked task
// waiting on; an answer resumes it with the person's words, and so does a
// message no model could judge.
func TestUnderAQuestionTheTriageDecides(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("triage-frage")
	s.ohneLaeufe(agent.ID)
	modell := &frageModell{}
	s.srv.OrgLLM = func(context.Context, uuid.UUID) (llm.Provider, error) { return modell, nil }
	admin := teamLogin(t, s)
	base := "/api/v1/agents/" + agent.ID.String()

	created := admin.expect(http.MethodPost, base+"/messages", map[string]any{"text": "Mach einen Flyer."}, http.StatusCreated)
	taskID := uuid.MustParse(created["task"].(map[string]any)["id"].(string))
	convID := created["message"].(map[string]any)["conversation_id"].(string)
	admin.expect(http.MethodPatch, "/api/v1/org/chat-triage", map[string]any{"mode": "on"}, http.StatusOK)
	parken := func(frage string, vorschlaege ...string) {
		t.Helper()
		if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state='in_progress' WHERE id=$1`, taskID); err != nil {
			t.Fatal(err)
		}
		if _, err := s.backlog.Block(ctx, taskID, "wahl", "sitzung-1", frage, vorschlaege...); err != nil {
			t.Fatal(err)
		}
		s.srv.Nacherzaehlen(ctx)
	}
	zustand := func() backlog.Task {
		tk, err := s.backlog.Get(ctx, taskID)
		if err != nil {
			t.Fatal(err)
		}
		return tk
	}
	vorschlaege := func(text string) []any {
		for _, m := range nachrichten(t, admin, convID) {
			if m["text"] == text {
				v, _ := m["suggestions"].([]any)
				return v
			}
		}
		return nil
	}

	parken("Wie groß soll der Flyer werden?", "Klein", "Groß")
	if v := vorschlaege("Wie groß soll der Flyer werden?"); !slices.Equal(v, []any{"Klein", "Groß"}) {
		t.Fatalf("the question carries its suggestions: %v", v)
	}

	// Something else beside the question.
	admin.expect(http.MethodPost, base+"/messages", map[string]any{"text": "Prüf nebenbei die Visitenkarten."}, http.StatusAccepted)
	wartenAuf(t, "a task of its own", func() bool {
		alle, _ := s.backlog.ListByAgent(ctx, agent.ID, false)
		return len(alle) == 2
	})
	if zustand().State != backlog.StateBlocked {
		t.Fatal("other work must not wake the parked task")
	}

	// A question back.
	parken("Welches Format genau?")
	admin.expect(http.MethodPost, base+"/messages", map[string]any{"text": "Was ist der Unterschied?"}, http.StatusAccepted)
	wartenAuf(t, "the answer to the question back", func() bool { return len(vorschlaege("A5 ist ein halbes Blatt.")) == 2 })
	if zustand().State != backlog.StateBlocked {
		t.Fatal("a question back must not wake the parked task")
	}
	modell.mu.Lock()
	gesehen := modell.prompts[len(modell.prompts)-1]
	modell.mu.Unlock()
	if !strings.Contains(gesehen, "waits for an answer to your question: Welches Format genau?") {
		t.Fatalf("the turn has to see what the task waits for:\n%s", gesehen)
	}

	// The answer, in the person's words.
	parken("Also, wie groß?")
	admin.expect(http.MethodPost, base+"/messages", map[string]any{"text": "A5, bitte"}, http.StatusAccepted)
	wartenAuf(t, "the task resumes", func() bool { return zustand().State == backlog.StateOpen })
	if r := zustand().ResumeInput; r == nil || *r != "A5, bitte" {
		t.Fatalf("resumed with %v, want the person's own words", r)
	}

	// Without a model the message answers the question, as in #638.
	parken("Und die Auflage?")
	admin.expect(http.MethodPost, base+"/messages", map[string]any{"text": "300, der Drucker ist kaputt"}, http.StatusAccepted)
	wartenAuf(t, "the task resumes without a model", func() bool { return zustand().State == backlog.StateOpen })
	if alle, _ := s.backlog.ListByAgent(ctx, agent.ID, false); len(alle) != 2 {
		t.Fatalf("an answer became work: %d tasks", len(alle))
	}
}
