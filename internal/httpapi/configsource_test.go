package httpapi

import (
	"os"
	"regexp"
	"testing"
)

// The lock hangs on the pattern of a route and sits in rbac. A route that is
// renamed, or that does not pass through rbac, would silently be open again.
func TestRepositoryOwnedRoutesExistAndAreChecked(t *testing.T) {
	src, err := os.ReadFile("server.go")
	if err != nil {
		t.Fatal(err)
	}
	checked := map[string]bool{}
	for _, m := range regexp.MustCompile(`mux\.Handle\("([^"]+)",\s*s\.(rbac|agentAccess|stageScoped)\(`).FindAllStringSubmatch(string(src), -1) {
		checked[m[1]] = true
	}
	for p := range repositoryOwned {
		if !checked[p] {
			t.Errorf("%q is no route behind rbac", p)
		}
	}
}
