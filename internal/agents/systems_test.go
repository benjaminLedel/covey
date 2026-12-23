package agents

import (
	"slices"
	"testing"
)

func TestSuggestSystems(t *testing.T) {
	have := []System{
		{"browser", "Browser (headless Chrome)"}, {"confluence", "Confluence"}, {"email", "Email (IMAP/SMTP)"},
		{"github", "GitHub"}, {"jira", "Jira"}, {"m365", "Microsoft 365"}, {"zendesk", "Zendesk Support"},
		{"shop", "Web Shop"},
	}
	for name, c := range map[string]struct {
		soul string
		want []string
	}{
		"the kind of work":         {"# Ada\n\n## Rolle\nDu beantwortest Anfragen von Kunden im Support.\n", []string{"zendesk", "email"}},
		"what is named goes first": {"# Ada\n\nYou answer customer questions and file bugs in Jira.", []string{"jira", "zendesk", "email"}},
		"a label of several words": {"You keep the web shop in order.", []string{"shop"}},
		"nothing recognised":       {"# Ada\n\nYou water the plants.", nil},
		"the name is no hint":      {"# Support Jira\n\nYou water the plants.", nil},
		"nothing written":          {"", nil},
	} {
		if got := SuggestSystems(c.soul, have); !slices.Equal(got, c.want) {
			t.Errorf("%s: %v, want %v", name, got, c.want)
		}
	}
	if got := SuggestSystems("github jira confluence browser zendesk", have); len(got) != maxSuggested {
		t.Errorf("no more than %d: %v", maxSuggested, got)
	}
}
