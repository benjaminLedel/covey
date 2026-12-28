package messenger

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"unicode/utf8"

	"github.com/google/uuid"
)

func TestMarkdownBecomesWhatTelegramTakes(t *testing.T) {
	for in, want := range map[string]string{
		"# Offers <today>":                 "<b>Offers &lt;today&gt;</b>",
		"- **two** of `a<b` & c":           "• <b>two</b> of <code>a&lt;b</code> &amp; c",
		"see [here](https://e.x/?a=1&b=2)": `see <a href="https://e.x/?a=1&amp;b=2">here</a>`,
		"[no](javascript:x)":               "[no](javascript:x)",
		"```go\na < b\n**c**\n```":         "<pre>a &lt; b\n**c**</pre>",
		"```\nnever closed":                "<pre>never closed</pre>",
		"<b>not ours</b> 2 * 3 * 4":        "&lt;b&gt;not ours&lt;/b&gt; 2 * 3 * 4",
		`"><a href="x">`:                   `&#34;&gt;&lt;a href=&#34;x&#34;&gt;`,
	} {
		if got := toHTML(in); got != want {
			t.Errorf("%q: %q, want %q", in, got, want)
		}
	}
}

func TestALongTextIsSplitWhereItMay(t *testing.T) {
	text := strings.Repeat("äöü ", 30) + "\n\n" + strings.Repeat("word ", 60)
	parts := split(text, 200)
	if len(parts) < 3 || strings.HasSuffix(parts[0], "word") {
		t.Fatalf("%d parts: %q", len(parts), parts)
	}
	for _, p := range parts {
		if n := utf8.RuneCountInString(p); n > 200 || !utf8.ValidString(p) {
			t.Fatalf("a part of %d: %q", n, p)
		}
	}
	if got := strings.Fields(strings.Join(parts, " ")); len(got) != 90 {
		t.Fatalf("%d words are left", len(got))
	}
	if got := split(strings.Repeat("x", 450), 200); len(got) != 3 {
		t.Fatalf("without a gap: %d parts", len(got))
	}
}

func TestANameInFrontChoosesTheAgent(t *testing.T) {
	list := []Partner{{Name: "Mira", Agent: uuid.New()}, {Name: "Mira Holm", Agent: uuid.New()}}
	for in, want := range map[string]string{
		"Mira, what is new?": "Mira|what is new?", "@mira holm look": "Mira Holm|look", "@Mira look": "Mira|look",
		"Mira is ill": "|Mira is ill", "@Miranda, hi": "|@Miranda, hi", "@Mira": "|@Mira",
	} {
		p, rest := addressed(list, in)
		name := ""
		if p != nil {
			name = p.Name
		}
		if name+"|"+rest != want {
			t.Errorf("%q: %q for %q, want %s", in, rest, name, want)
		}
	}
}

func TestEveryWordInEveryLanguage(t *testing.T) {
	for key, list := range words {
		if len(list) != len(languages) {
			t.Fatalf("%s: %d texts", key, len(list))
		}
		for i, text := range list {
			for _, field := range []string{"{name}", "{email}", "{file}"} {
				if strings.Contains(list[1], field) && !strings.Contains(text, field) && key != "unreachable" {
					t.Errorf("%s in %s has no %s", key, languages[i], field)
				}
			}
		}
	}
	if language("pt-BR") != "pt" || language("sv") != "en" || word("de", "now", "name", "Mira")[:2] != "Du" {
		t.Fatal("languages are not found")
	}
}

// The key is part of the address and must not reach a log or an answer.
func TestNoErrorNamesTheKey(t *testing.T) {
	const key = "12345:secret-key-of-the-bot"
	down := httptest.NewServer(http.NotFoundHandler())
	down.Close()
	_, err := newTelegram(down.URL, key).Bot(context.Background())
	if err == nil || strings.Contains(err.Error(), "secret") {
		t.Fatalf("unreachable: %v", err)
	}
	answers := `{"ok":false,"error_code":401,"description":"Unauthorized"}`
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write([]byte(answers)) }))
	defer up.Close()
	if _, err := newTelegram(up.URL, key).Bot(context.Background()); !errors.Is(err, ErrUnauthorised) {
		t.Fatalf("a wrong key: %v", err)
	}
	answers = `<html>`
	if _, err := newTelegram(up.URL, key).Bot(context.Background()); err == nil || strings.Contains(err.Error(), "secret") {
		t.Fatalf("no JSON: %v", err)
	}
}

func TestAnApprovalIsOnlyAskedForWhatCanBeSeen(t *testing.T) {
	text, whole := item{Action: "zammad:reply", Params: []byte(`{"text":"**Yes** ` + "```" + `","ticket":4}`)}.approvalText()
	if !whole || !strings.Contains(text, "ticket:") || strings.Count(text, "```") != 4 {
		t.Fatalf("%v %q", whole, text)
	}
	if _, whole := (item{Action: "zammad:reply", Params: []byte(`{"text":"` + strings.Repeat("a", 900) + `"}`)}).approvalText(); whole {
		t.Fatal("a cut text counts as seen")
	}
	if _, whole := (item{Action: "browser:pay", Params: []byte(`{"amount":"1"}`)}).approvalText(); whole {
		t.Fatal("a purchase can be approved in a messenger")
	}
	if _, whole := (item{Action: "x", Params: []byte(`null`)}).approvalText(); !whole {
		t.Fatal("nothing hidden, and yet not whole")
	}
}
