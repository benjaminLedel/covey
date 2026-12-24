package integration

import (
	"context"
	"errors"
	"net/http"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/chat"
	"covey/internal/llm"
)

// TestSuggestionsStandBesideTheLastWord (#933): they are put beside a message
// that has none, once, and only while nothing was said after it.
func TestSuggestionsStandBesideTheLastWord(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("followup-agent")
	store := chat.New(s.pool)
	conv := direkt(t, s, s.adminID, agent.ID)
	first, err := sagt(ctx, store, conv, chat.Agent(agent.ID), "Two are open.")
	if err != nil {
		t.Fatal(err)
	}
	put := func(m chat.Message, text string, want bool) {
		t.Helper()
		if set, err := store.Suggest(ctx, m.ID, []string{text}); err != nil || set != want {
			t.Fatalf("%q: %v, %v", text, set, err)
		}
	}
	put(first, "Remind them", true)
	put(first, "Something else", false)
	page, err := store.Page(ctx, conv, nil, 5)
	if err != nil || len(page) != 1 || len(page[0].Suggestions) != 1 || page[0].Suggestions[0] != "Remind them" {
		t.Fatalf("beside the message: %+v, %v", page, err)
	}
	second, err := sagt(ctx, store, conv, chat.Agent(agent.ID), "One is paid.")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := sagt(ctx, store, conv, chat.Human(s.adminID), "Good."); err != nil {
		t.Fatal(err)
	}
	put(second, "Too late", false)
}

// folgeModell answers the turn that writes suggestions, and counts it.
type folgeModell struct {
	mu      sync.Mutex
	antwort string
	fehler  error
	gefragt int
}

func (*folgeModell) Name() string { return "folge" }

func (m *folgeModell) Complete(context.Context, llm.Request) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.gefragt++
	return m.antwort, m.fehler
}

func (m *folgeModell) stand() int {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.gefragt
}

// Opening a conversation makes up for suggestions its last word never got
// (#946): once, also when it asks something, and also when nothing came of it.
func TestOpeningAConversationWritesItsSuggestions(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	m := &folgeModell{}
	s.srv.OrgLLM = func(context.Context, uuid.UUID) (llm.Provider, error) { return m, nil }
	admin := teamLogin(t, s)
	admin.expect(http.MethodPatch, "/api/v1/org/chat-triage", map[string]any{"mode": "on"}, http.StatusOK)
	store := chat.New(s.pool)

	last := func(agent uuid.UUID) map[string]any {
		entries := admin.expect(http.MethodGet, "/api/v1/agents/"+agent.String()+"/thread", nil, http.StatusOK)["entries"].([]any)
		return entries[len(entries)-1].(map[string]any)
	}
	begin := func(slug, text string) (uuid.UUID, chat.Message) {
		agent := s.newSupportAgent(slug)
		s.ohneLaeufe(agent.ID)
		msg, err := sagt(ctx, store, direkt(t, s, s.adminID, agent.ID), chat.Agent(agent.ID), text)
		if err != nil {
			t.Fatal(err)
		}
		return agent.ID, msg
	}
	// thought waits until the message carries a list, an empty one included.
	thought := func(id uuid.UUID) {
		t.Helper()
		for range 200 {
			if msg, err := store.Message(ctx, id); err == nil && chat.Suggested(msg) {
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Fatal("nobody thought about this message")
	}

	m.antwort = `["Yes, send it","No, wait"]`
	agent, msg := begin("followup-ask", "The reminder is written. Shall I send it?")
	last(agent)
	thought(msg.ID)
	if got, _ := last(agent)["suggestions"].([]any); len(got) != 2 || got[0] != "Yes, send it" {
		t.Fatalf("a question gets its answers: %v", got)
	}
	last(agent)
	if n := m.stand(); n != 1 {
		t.Errorf("asked %d times for one message", n)
	}

	m.antwort = "[]"
	agent, msg = begin("followup-none", "Good morning.")
	last(agent)
	thought(msg.ID)
	last(agent)
	if n := m.stand(); n != 2 {
		t.Errorf("nothing likely is an answer too: asked %d times", n)
	}

	// Two weeks on, the matter is over.
	agent, msg = begin("followup-old", "Two are open.")
	if _, err := s.pool.Exec(ctx, `UPDATE conversation_messages SET created_at = now() - interval '20 days' WHERE id=$1`, msg.ID); err != nil {
		t.Fatal(err)
	}
	last(agent)

	// A turn that fails is not repeated with every look.
	m.fehler = errors.New("overloaded")
	agent, _ = begin("followup-fails", "One is paid.")
	for range 5 {
		last(agent)
		time.Sleep(50 * time.Millisecond)
	}
	if n := m.stand(); n != 3 {
		t.Errorf("one more call was expected, for the failing one: %d", n)
	}
}
