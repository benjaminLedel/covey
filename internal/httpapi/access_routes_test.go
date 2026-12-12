package httpapi

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

// Every route on one agent, or on an object that hangs off one, must pass
// through the access check (FR-004). A route that forgets it would hand a
// private agent to every seat; this test is the boundary's guard, since a new
// route is added in one line and the check is easy to leave out.
func TestEveryAgentRouteChecksAccess(t *testing.T) {
	src, err := os.ReadFile("server.go")
	if err != nil {
		t.Fatal(err)
	}
	route := regexp.MustCompile(`mux\.Handle\("(GET|POST|PUT|PATCH|DELETE) (/api/v1/(agents|tasks|stages|memories)/\{id\}[^"]*)"`)
	guard := map[string]string{"agents": "s.agentAccess(", "tasks": "s.taskScoped(",
		"stages": "s.stageScoped(", "memories": "s.pageScoped("}
	n := 0
	for i, line := range strings.Split(string(src), "\n") {
		m := route.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		n++
		if !strings.Contains(line, guard[m[3]]) {
			t.Errorf("server.go:%d: %s %s does not go through %s…)", i+1, m[1], m[2], guard[m[3]])
		}
	}
	if n < 90 {
		t.Fatalf("only %d routes found: has the registration moved out of server.go?", n)
	}
}
