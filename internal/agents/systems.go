package agents

import (
	"slices"
	"strings"
	"unicode"
)

// maxSuggested keeps the proposal a proposal: more than this is the list again.
const maxSuggested = 4

// System is a target system as far as a suggestion needs it.
type System struct{ Name, Label string }

// SuggestSystems picks from the systems there are those an agent with this
// brief probably needs, the likeliest first: what the text names, then what
// that kind of work is usually done in. It only proposes; access is given by a
// person. A brief it does not recognise gets no suggestion rather than a guess.
func SuggestSystems(soul string, have []System) []string {
	work := brief(soul)
	words := spaced(work)
	var out []string
	add := func(name string) {
		if len(out) < maxSuggested && !slices.Contains(out, name) {
			out = append(out, name)
		}
	}
	for _, s := range have {
		label, _, _ := strings.Cut(s.Label, "(")
		if named(words, s.Name) || named(words, label) {
			add(s.Name)
		}
	}
	if t := tradeOf(work); t != nil {
		for _, name := range t.systems {
			if slices.ContainsFunc(have, func(s System) bool { return s.Name == name }) {
				add(name)
			}
		}
	}
	return out
}

// brief is the text without its headings: the first one is the agent's name,
// and the bird in it is no hint at the work.
func brief(soul string) string {
	lines := strings.Split(soul, "\n")
	return strings.TrimSpace(strings.Join(slices.DeleteFunc(lines, func(l string) bool {
		return strings.HasPrefix(strings.TrimSpace(l), "#")
	}), "\n"))
}

// spaced is the text as lower-case words with one space around each.
func spaced(text string) string {
	return " " + strings.Join(strings.FieldsFunc(strings.ToLower(text), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r)
	}), " ") + " "
}

func named(words, name string) bool {
	n := spaced(name)
	return strings.TrimSpace(n) != "" && strings.Contains(words, n)
}
