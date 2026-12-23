package chat

import (
	"slices"
	"strings"
	"testing"
)

func TestSuggestionsAreBounded(t *testing.T) {
	got := Suggestions([]string{" Tag der\nTür ", "tag der tür", "", strings.Repeat("x", 61), "B", "C", "D", "E"})
	if want := []string{"Tag der Tür", "B", "C", "D"}; !slices.Equal(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestSuggestionsTravelInTheMeta(t *testing.T) {
	voice := map[string]string{"voice": "Ada"}
	m := WithSuggestions(voice, []string{"Ja", "Nein"})
	if got := suggestionsIn(m); !slices.Equal(got, []string{"Ja", "Nein"}) || m["voice"] != "Ada" {
		t.Fatalf("got %q in %v", got, m)
	}
	if len(voice) != 1 {
		t.Fatal("the caller's meta was changed")
	}
	if m := WithSuggestions(voice, nil); len(m) != 1 {
		t.Fatalf("no suggestions, but %v", m)
	}
}

// Only an answer that asks carries suggestions: an acknowledgement of work
// waits for nothing, so there is nothing to answer.
func TestOnlyAnAnswerCarriesSuggestions(t *testing.T) {
	for action, want := range map[string]int{"answer": 2, "task": 0} {
		e, err := lesen(`{"action":"` + action + `","title":"T","text":"Welches Format?","suggestions":["A","B"]}`)
		if err != nil {
			t.Fatal(err)
		}
		if got := len(suggestionsIn(e.AnswerMeta())); got != want {
			t.Errorf("%s: %d suggestions, want %d", action, got, want)
		}
	}
}
