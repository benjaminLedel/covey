package chat

import (
	"encoding/json"
	"strings"
)

/* Suggested answers (#903).
 *
 * An agent that asks may offer a few short answers beside its question, and
 * the surfaces show them as buttons: one tap instead of a typed sentence. A
 * suggestion is what the person would say, so tapping it sends exactly that —
 * through the same doors, with the same checks, as if it had been typed.
 *
 * They are a model's text and are bounded here, where they enter, not in
 * each surface. */

const (
	// MetaSuggestions holds the suggestions of a message as a JSON list; the
	// meta knows only strings.
	MetaSuggestions = "suggestions"
	// SuggestionsMax and SuggestionMax bound how many there are and how long
	// one may be: they are buttons, not a menu.
	SuggestionsMax = 4
	SuggestionMax  = 60
)

// Suggestions keeps what can stand on a button: one line, short, each once.
// A suggestion that is too long is left out rather than cut — tapped, a cut
// one would say something nobody meant.
func Suggestions(in []string) []string {
	var out []string
	seen := map[string]bool{}
	for _, s := range in {
		s = strings.Join(strings.Fields(s), " ")
		key := strings.ToLower(s)
		if s == "" || len([]rune(s)) > SuggestionMax || seen[key] {
			continue
		}
		seen[key] = true
		if out = append(out, s); len(out) == SuggestionsMax {
			break
		}
	}
	return out
}

// WithSuggestions is meta with the suggestions in it: a copy, as WithSpoken
// makes one. Without any it is meta unchanged.
func WithSuggestions(meta map[string]string, suggestions []string) map[string]string {
	list := Suggestions(suggestions)
	if len(list) == 0 {
		return meta
	}
	raw, err := json.Marshal(list)
	if err != nil {
		return meta
	}
	out := make(map[string]string, len(meta)+1)
	for k, v := range meta {
		out[k] = v
	}
	out[MetaSuggestions] = string(raw)
	return out
}

// suggestionsIn reads them back; nil for a message without any.
func suggestionsIn(meta map[string]string) []string {
	var out []string
	if raw := meta[MetaSuggestions]; raw != "" {
		_ = json.Unmarshal([]byte(raw), &out)
	}
	return out
}
