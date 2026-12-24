package chat

import (
	"context"
	"slices"
	"strings"
	"testing"
)

// The turn sees who the colleague is and the conversation, is told its
// language, and answers with at most three; nothing likely is no error.
func TestFollowupsFollowTheConversation(t *testing.T) {
	m := &fangModell{antwort: "```json\n[\"Schreib Papierhaus eine Erinnerung\",\"Wann war Musterdruck fällig?\",\"Beide auflisten\",\"Noch eine\"]\n```"}
	said := []Beitrag{{Wer: "Ada", Text: "Welche Rechnungen sind offen?"}, {Wer: "you", Text: "Zwei sind noch offen: Musterdruck und Papierhaus."}}
	got, err := Followups(context.Background(), m, Rahmen{Rolle: "Buchhaltung"}, said)
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{"Schreib Papierhaus eine Erinnerung", "Wann war Musterdruck fällig?", "Beide auflisten"}; !slices.Equal(got, want) {
		t.Fatalf("got %q", got)
	}
	for _, want := range []string{"Buchhaltung", "Welche Rechnungen sind offen?", "last message:\nZwei sind noch offen", "German"} {
		if !strings.Contains(m.prompt, want) {
			t.Errorf("the prompt lacks %q:\n%s", want, m.prompt)
		}
	}
	m.antwort = "[]"
	if got, err := Followups(context.Background(), m, Rahmen{}, said); err != nil || len(got) != 0 {
		t.Fatalf("nothing likely: %q, %v", got, err)
	}
	m.antwort = `{"action":"answer"}`
	if _, err := Followups(context.Background(), m, Rahmen{}, said); err == nil {
		t.Fatal("no list is an error")
	}
}
