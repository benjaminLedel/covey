package agents

import (
	"strings"
	"testing"
)

func TestIndependenceSection(t *testing.T) {
	if s := IndependenceSection(IndependenceDefault); s != "" {
		t.Fatalf("the default changes the prompt: %q", s)
	}
	seen := map[string]bool{}
	for _, level := range IndependenceLevels {
		s := IndependenceSection(level)
		if seen[s] {
			t.Fatalf("%q reads like another level", level)
		}
		seen[s] = true
		if level != IndependenceDefault && !strings.Contains(s, "never look for a way\naround it") {
			t.Fatalf("%q does not say that approvals stay", level)
		}
	}
	if ValidIndependence("always") {
		t.Fatal("an unknown level is accepted")
	}
}
