package orchestrator

import (
	"context"
	"slices"
	"testing"

	"covey/internal/agents"
	"covey/internal/egress"
)

func TestWebToolsGoWhereTheBrowserReaches(t *testing.T) {
	for _, c := range []struct {
		name          string
		own           []string // COVEY_RUNTIME_TOOLS
		base          []string
		fetch, search bool
		doc           string
	}{
		{"open network", nil, []string{egress.MatchAll}, false, false, agents.WebDoc},
		{"search page allowed", nil, []string{"*.bing.com"}, false, false, agents.WebDoc},
		{"closed network", nil, []string{"api.anthropic.com"}, false, true, agents.WebDocNoSearch},
		{"the operator's own list", []string{"Bash", "WebFetch", "WebSearch"}, []string{egress.MatchAll}, true, true, agents.WebDoc},
	} {
		o := New(Options{RuntimeTools: c.own, EgressBase: c.base})
		tools, doc := o.webTools(context.Background(), agents.Agent{})
		if slices.Contains(tools, "WebFetch") != c.fetch || slices.Contains(tools, "WebSearch") != c.search || doc != c.doc {
			t.Errorf("%s: %v", c.name, tools)
		}
		if !slices.Contains(tools, "Bash") || (c.own == nil && !slices.Contains(o.RuntimeTools, "WebFetch")) {
			t.Errorf("%s: more went than the web tools", c.name)
		}
	}
}
