package chat

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/llm"
)

func TestLesen(t *testing.T) {
	faelle := []struct {
		name string
		roh  string
		will Aktion
		fehl bool
	}{
		{"nacktes JSON", `{"action":"answer","text":"Ja, heute Morgen."}`, AktionAntwort, false},
		{"im Codeblock", "```json\n{\"action\":\"task\",\"title\":\"Rechnung prüfen\",\"body\":\"…\"}\n```", AktionAufgabe, false},
		{"mit Vorrede", `Sure! {"action":"answer","text":"👀"}`, AktionAntwort, false},
		{"Antwort ohne Text", `{"action":"answer","text":"  "}`, "", true},
		{"Aufgabe ohne Titel", `{"action":"task","body":"x"}`, "", true},
		{"unbekannte Aktion", `{"action":"delegate"}`, "", true},
		// #457: a short chat line without any JSON is what the model said to
		// the people — an answer, not a failed triage.
		{"nacktes Emoji", "😀", AktionAntwort, false},
		{"kurzer Satz ohne JSON", "Hey Ada, alles gut hier — ich sitz an der Globex-Rechnung.", AktionAntwort, false},
		{"leer", "   ", "", true},
		{"kaputtes JSON", `{"action":"answer","text":"Hallo`, "", true},
		{"halbe Klammer", `"action":"task","title":"x"}`, "", true},
		{"Codeblock ohne JSON", "```\nhallo\n```", "", true},
		{"zu lang für einen Zuruf", strings.Repeat("Das ist ein langer Satz. ", 20), "", true},
	}
	for _, f := range faelle {
		t.Run(f.name, func(t *testing.T) {
			e, err := lesen(f.roh)
			if f.fehl {
				if err == nil {
					t.Fatalf("expected an error, got %+v", e)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if e.Aktion != f.will {
				t.Fatalf("action: %q", e.Aktion)
			}
		})
	}
}

// TestLesenKennt die drei Aktionen — und lehnt die Notiz ohne Ziel ab. Eine
// Notiz ohne Aufgabe wäre ein Text, der nirgends landet, und genau das darf
// bei einer Nachricht nie passieren.
func TestLesenNotiz(t *testing.T) {
	e, err := lesen(`{"action":"note","task":"ab12","text":"Der Kunde hat nachgereicht."}`)
	if err != nil {
		t.Fatal(err)
	}
	if e.Aktion != AktionNotiz || e.Aufgabe != "ab12" {
		t.Fatalf("note: %+v", e)
	}
	if _, err := lesen(`{"action":"note","text":"ohne Ziel"}`); err == nil {
		t.Fatal("a note without a task must not pass")
	}
	if _, err := lesen(`{"action":"note","task":"ab12"}`); err == nil {
		t.Fatal("a note without text must not pass")
	}
}

// TestLesenDirektBehaeltDenText: the reply is posted as it came, trimmed.
func TestLesenDirektBehaeltDenText(t *testing.T) {
	e, err := lesen("  👋 \n")
	if err != nil {
		t.Fatal(err)
	}
	if e.Aktion != AktionAntwort || e.Text != "👋" {
		t.Fatalf("direct reply: %+v", e)
	}
}

// TestRaumBeschreibtDieGruppe: in a group the agent is told who else reads
// along and that it is one colleague among them (#440, #457); the sentence
// about being addressed belongs to the triage only. A direct conversation
// gets nothing — the person is described already.
func TestRaumBeschreibtDieGruppe(t *testing.T) {
	ich, kollege := uuid.New(), uuid.New()
	gruppe := Conversation{Kind: KindGroup, Title: "Rechnungen", Members: []Member{
		{Kind: MemberAgent, ID: ich, Name: "Demo"},
		{Kind: MemberAgent, ID: kollege, Name: "Quirina"},
		{Kind: MemberHuman, ID: uuid.New(), Name: "Ada Lovelace"},
	}}
	r := Raum(gruppe, ich, "Ada Lovelace", true)
	for _, will := range []string{`"Rechnungen"`, "Quirina (AI colleague)", "Ada Lovelace", "one colleague among them", "Address Ada by name", "addresses you"} {
		if !strings.Contains(r, will) {
			t.Errorf("group text lacks %q: %s", will, r)
		}
	}
	if strings.Contains(r, "Demo") {
		t.Errorf("the agent itself is not a member it talks to: %s", r)
	}
	if strings.Contains(Raum(gruppe, ich, "Ada Lovelace", false), "addresses you") {
		t.Error("the narration was not addressed by a new message")
	}
	if !strings.Contains(Raum(gruppe, ich, "", true), "first name") {
		t.Error("without a known author the agent is still told to use the first name")
	}
	if Raum(Conversation{Kind: KindDirect, Members: gruppe.Members}, ich, "Ada Lovelace", true) != "" {
		t.Error("a direct conversation has no group text")
	}
}

// fangModell answers with a fixed text and keeps what it was shown.
type fangModell struct {
	antwort        string
	system, prompt string
}

func (m *fangModell) Name() string { return "fang" }
func (m *fangModell) Complete(_ context.Context, req llm.Request) (string, error) {
	m.system, m.prompt = req.System, req.Messages[0].Content
	return m.antwort, nil
}

// TestErzaehlenSiehtDieGruppe: the narration gets the frame the triage gets —
// in a group, who reads along.
func TestErzaehlenSiehtDieGruppe(t *testing.T) {
	m := &fangModell{antwort: "Ada, die Rechnung war doppelt gebucht."}
	r := Rahmen{Rolle: "Demo — Support", Gegenueber: "Ada Lovelace", Raum: "This is the group conversation \"Rechnungen\"."}
	text, err := Erzaehlen(context.Background(), m, r, nil, "Rechnung prüfen", "done", "Doppelt gebucht, storniert.")
	if err != nil || text == "" {
		t.Fatal(text, err)
	}
	for _, will := range []string{"Demo — Support", "Ada Lovelace", "group conversation", "Doppelt gebucht"} {
		if !strings.Contains(m.prompt, will) {
			t.Errorf("narration prompt lacks %q", will)
		}
	}
	if !strings.Contains(m.system, "Never ask for a password") {
		t.Error("the prompt lets the agent ask for a password in the chat (#961)")
	}
	if !strings.Contains(m.system, "Never talk about the machinery") {
		t.Error("the narration must be told not to talk about tasks and runs")
	}
}

// TestLesenNotizMitAntwort: a note carries what the agent says in the
// conversation (#460); without one it is still a note.
func TestLesenNotizMitAntwort(t *testing.T) {
	e, err := lesen(`{"action":"note","task":"ab12","text":"Gutschrift über 1.240 €.","reply":"Danke, nehm ich mit."}`)
	if err != nil {
		t.Fatal(err)
	}
	if e.Antwort != "Danke, nehm ich mit." || e.Text != "Gutschrift über 1.240 €." {
		t.Fatalf("note with reply: %+v", e)
	}
}

// TestLesenKonfig: a config decision (#491) carries what to change; without
// it there is nothing the assistant could draft.
func TestLesenKonfig(t *testing.T) {
	e, err := lesen(`{"action":"config","title":"Alle zwei Stunden","change":"HEARTBEAT.md: alle 2h statt 30m.","text":"Entworfen, {approvers} kann es annehmen."}`)
	if err != nil {
		t.Fatal(err)
	}
	if e.Aktion != AktionKonfig || e.Aenderung == "" || e.Titel != "Alle zwei Stunden" || !strings.Contains(e.Text, ApproversPlatzhalter) {
		t.Fatalf("config: %+v", e)
	}
	if _, err := lesen(`{"action":"config","title":"x","text":"y"}`); err == nil {
		t.Fatal("a config decision without a change must not pass")
	}
}

// TestKonfigNurWennAngeboten: the fifth choice and the heartbeat reach the
// turn only while the organisation has the trial on (#491). Off, the prompt
// is the one it was before.
func TestKonfigNurWennAngeboten(t *testing.T) {
	m := &fangModell{antwort: `{"action":"answer","text":"Hi!"}`}
	takt := "- alle: 30m titel: Postfach aufgabe: Tickets sichten."
	if _, err := Triagieren(context.Background(), m, Rahmen{Rolle: "Demo", Takt: takt}, "", nil, nil, nil, "Hallo", nil); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(m.system, `"action":"config"`) || strings.Contains(m.prompt, "HEARTBEAT.md") {
		t.Fatal("without the trial the turn must not be offered config or see the heartbeat")
	}
	if _, err := Triagieren(context.Background(), m, Rahmen{Rolle: "Demo", Vorschlaege: true, Takt: takt}, "", nil, nil, nil, "Hallo", nil); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(m.system, `"action":"config"`) || !strings.Contains(m.system, ApproversPlatzhalter) {
		t.Fatal("with the trial on the turn is offered config")
	}
	if !strings.Contains(m.prompt, "alle: 30m") {
		t.Fatalf("the heartbeat must be in the prompt:\n%s", m.prompt)
	}
}

// TestTriageFuerSpaeter (#956): the turn is told the person's clock and may
// name when a task starts.
func TestTriageFuerSpaeter(t *testing.T) {
	m := &fangModell{antwort: `{"action":"task","title":"Look again","body":"Look","at":"2030-01-31T09:00","text":"Will do."}`}
	now := time.Date(2030, 1, 30, 14, 5, 0, 0, time.FixedZone("", 3600))
	e, err := Triagieren(context.Background(), m, Rahmen{Rolle: "Demo", Jetzt: now}, "", nil, nil, nil, "Look again tomorrow at nine", nil)
	if err != nil || e.Aktion != AktionAufgabe || e.Wann != "2030-01-31T09:00" {
		t.Fatalf("%+v, %v", e, err)
	}
	if !strings.Contains(m.prompt, "Wednesday, 2030-01-30 14:05 (+01:00)") {
		t.Fatalf("the clock is missing:\n%s", m.prompt)
	}
}

// TestTriageRegelmaessig (#957): a decision may name a rhythm, and the turn
// knows what is repeated for this conversation already.
func TestTriageRegelmaessig(t *testing.T) {
	m := &fangModell{antwort: `{"action":"task","title":"Send the numbers","body":"Send","every":"mon 09:00","text":"Will do."}`}
	e, err := Triagieren(context.Background(), m, Rahmen{Rolle: "Demo", Regelmaessig: []string{"Read the list — day 09:00"}}, "", nil, nil, nil, "The numbers every Monday", nil)
	if err != nil || e.Aktion != AktionAufgabe || e.Wiederholt != "mon 09:00" {
		t.Fatalf("%+v, %v", e, err)
	}
	if !strings.Contains(m.prompt, "Read the list — day 09:00") {
		t.Fatalf("what repeats is missing:\n%s", m.prompt)
	}
}

type mithoerer struct{ req llm.Request }

func (*mithoerer) Name() string { return "test" }
func (m *mithoerer) Complete(_ context.Context, req llm.Request) (string, error) {
	m.req = req
	return `{"action":"answer","text":"Yes."}`, nil
}

// TestTheTurnNamesTheLanguageOfTheMessage (#910): an agent described in
// German is told by name that an English message gets an English answer.
func TestTheTurnNamesTheLanguageOfTheMessage(t *testing.T) {
	for nachricht, will := range map[string]string{
		"Is 300 euros for a thousand flyers reasonable, roughly?": "(This message is in English.",
		"Sind 300 Euro für tausend Flyer ungefähr in Ordnung?":    "(This message is in German.",
		"👍": "",
	} {
		m := &mithoerer{}
		if _, err := Triagieren(context.Background(), m, Rahmen{Seele: "Du bist Kurt und redest kurz."}, "", nil, nil, nil, nachricht, nil); err != nil {
			t.Fatal(err)
		}
		got := m.req.Messages[0].Content
		if will == "" && strings.Contains(got, "(This message is in") || !strings.Contains(got, will) {
			t.Errorf("%q: the prompt ends %q", nachricht, got[max(0, len(got)-200):])
		}
	}
}

// reihum gives one answer after the other.
type reihum struct {
	antworten []string
	gefragt   []llm.Request
}

func (m *reihum) Name() string { return "reihum" }
func (m *reihum) Complete(_ context.Context, req llm.Request) (string, error) {
	m.gefragt = append(m.gefragt, req)
	a := m.antworten[0]
	m.antworten = m.antworten[1:]
	return a, nil
}

// "Sure, I'll have a look" without the JSON object was posted as the answer,
// and no task existed (#923).
func TestTriageAsksAgainForASentenceWithoutFormat(t *testing.T) {
	const zusage = "Klar, Ada, ich schau mir das an und melde mich."
	aufgabe := `{"action":"task","title":"Fahrradtrends suchen","body":"Neue Trends im Web suchen.","text":"Klar, ich schau nach."}`
	frage := func(m *reihum) Entscheidung {
		t.Helper()
		e, err := Triagieren(context.Background(), m, Rahmen{}, "", nil, nil, nil, "such nach neuen Fahrradtrends", nil)
		if err != nil {
			t.Fatal(err)
		}
		return e
	}
	m := &reihum{antworten: []string{zusage, aufgabe}}
	if e := frage(m); e.Aktion != AktionAufgabe || e.Titel == "" {
		t.Errorf("the promise stayed an answer: %+v", e)
	}
	if n := m.gefragt[1].Messages; len(n) != 3 || n[1].Content != zusage || n[2].Role != "user" {
		t.Errorf("the second question does not carry the first answer: %+v", n)
	}
	// It keeps to its sentence: then that is what it says.
	if e := frage(&reihum{antworten: []string{zusage, zusage}}); e.Aktion != AktionAntwort || e.Text != zusage {
		t.Errorf("got %+v", e)
	}
	// An emoji is not asked about.
	m = &reihum{antworten: []string{"👍"}}
	if e := frage(m); e.Aktion != AktionAntwort || len(m.gefragt) != 1 {
		t.Errorf("got %+v after %d questions", e, len(m.gefragt))
	}
}
