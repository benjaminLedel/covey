package agents

import (
	"slices"
	"strings"
	"testing"
)

func TestSlugify(t *testing.T) {
	cases := map[string]string{
		"Renate Büroklammer":    "renate-bueroklammer",
		"Dr. Dr. Egon Rastlos":  "dr-dr-egon-rastlos",
		"Reg of Clipboard":      "reg-of-clipboard",
		"Käthe Groß-Schön":      "kaethe-gross-schoen",
		"  --Hans-Peter--  ":    "hans-peter",
		"Wuselbert Wibbelzahn":  "wuselbert-wibbelzahn",
		"Heinz-Rüdiger W. Möpp": "heinz-ruediger-w-moepp",
	}
	for in, want := range cases {
		if got := Slugify(in); got != want {
			t.Errorf("Slugify(%q) = %q, want %q", in, got, want)
		}
	}
}

// A rolled name has to be usable as-is: a display name with a first and a last
// part, and a slug that survives being put into a URL. The generator is random,
// so this checks the properties rather than a value.
func TestRollName(t *testing.T) {
	for _, lang := range []string{"de", "en", "fr"} {
		for i := 0; i < 300; i++ {
			n := RollName(lang, "")
			if !strings.Contains(strings.TrimSpace(n.Name), " ") {
				t.Fatalf("%s: %q has no surname", lang, n.Name)
			}
			if n.Slug == "" || n.Slug != Slugify(n.Name) {
				t.Fatalf("%s: slug %q does not fit the name %q", lang, n.Slug, n.Name)
			}
			if strings.HasPrefix(n.Slug, "-") || strings.HasSuffix(n.Slug, "-") ||
				strings.Contains(n.Slug, "--") {
				t.Fatalf("%s: unusable slug %q", lang, n.Slug)
			}
		}
	}
}

// Many places show the first name alone: one that is there already is not
// proposed while others are left, and running out does not end the proposals.
func TestRollNameAvoidsTheFirstNamesInUse(t *testing.T) {
	for _, pool := range []struct {
		lang string
		p    namePool
	}{{"de-DE,de;q=0.9", poolDE}, {"en", poolEN}, {"fr", poolEN}} {
		var taken []string
		for _, first := range pool.p.firstNames[1:] {
			taken = append(taken, strings.ToUpper(first)+" Somebody")
		}
		for i := 0; i < 50; i++ {
			if n := RollName(pool.lang, "", taken...); !strings.HasPrefix(n.Name, pool.p.firstNames[0]+" ") {
				t.Fatalf("%s: %q, although only %s is free", pool.lang, n.Name, pool.p.firstNames[0])
			}
		}
		if n := RollName(pool.lang, "", append(taken, pool.p.firstNames[0])...); n.Slug == "" {
			t.Fatalf("%s: no name once every first name is taken", pool.lang)
		}
	}
}

// The surname fits the work, said in a role's name or in somebody's own words.
func TestRollNameFitsTheWork(t *testing.T) {
	for work, bird := range map[string]string{
		"Du sortierst Eingangsrechnungen und mahnst offene Zahlungen.":    "Goldammer",
		"Web-Recherche: sucht, vergleicht und fasst mit Quellen zusammen": "Falk",
		"Beantwortet Kundenanfragen im Helpdesk":                          "Schwalbe",
		"QA-Tester: prüft Änderungen im Browser":                          "Kiebitz",
		"Entwickler für das Backend":                                      "Specht",
		"Schreibt den Newsletter und Blogbeiträge":                        "Zeisig",
		"Prüft Verträge auf Datenschutz":                                  "Eulenberg",
		"QA-Tester (GitLab): entwickelt nichts, prüft nur":                "Kiebitz",
		"Plant Termine und Reisen":                                        "Storch",
		"顧客サポート":                                                          "Schwalbe",
	} {
		if !slices.Contains(fitting(work, true), bird) {
			t.Errorf("%q: %v, expected %s among them", work, fitting(work, true), bird)
		}
	}
	for _, work := range []string{"", "Macht dies und das.", "Latest news"} {
		if got := fitting(work, true); got != nil {
			t.Errorf("%q is no trade, got %v", work, got)
		}
	}
	for i := 0; i < 50; i++ {
		_, surname, _ := strings.Cut(RollName("en", "software developer").Name, " ")
		if !slices.Contains([]string{"Weaver", "Wren", "Siskin", "Nuthall"}, surname) {
			t.Fatalf("%s does not go with development", surname)
		}
	}
}
