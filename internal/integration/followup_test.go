package integration

import (
	"context"
	"testing"

	"covey/internal/chat"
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
