package runner

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"

	"github.com/google/uuid"
)

// Agents that start together share one proxy (#1015): the first brings it up,
// the others wait. The fake docker refuses a name in use, as the real one does.
func TestParallelStartsShareOneEgressProxy(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the fake binary is a shell script")
	}
	dir := t.TempDir()
	fake := filepath.Join(dir, "docker")
	script := `#!/bin/sh
case "$1" in
inspect) [ -d "` + dir + `/up" ] && echo true || echo false ;;
rm) rmdir "` + dir + `/up" 2>/dev/null ;;
run)
  sleep 0.1
  mkdir "` + dir + `/up" 2>/dev/null || { echo "Conflict. The container name is already in use"; exit 125; }
  echo run >> "` + dir + `/runs" ;;
esac
exit 0
`
	if err := os.WriteFile(fake, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	p := &Docker{RunnerID: uuid.New(), DockerBin: fake}
	var wg sync.WaitGroup
	for range 6 {
		wg.Go(func() {
			if err := p.ensureEgressProxy(context.Background()); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	runs, err := os.ReadFile(filepath.Join(dir, "runs"))
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(string(runs), "run"); n != 1 {
		t.Errorf("the proxy was started %d times, want once", n)
	}
}

// A renewal that failed is not one: the next start has to try again instead of
// settling for whatever proxy an earlier process left behind.
func TestFailedEgressProxyIsNotCountedAsRenewed(t *testing.T) {
	p := &Docker{RunnerID: uuid.New(), DockerBin: filepath.Join(t.TempDir(), "missing")}
	if err := p.ensureEgressProxy(context.Background()); err == nil {
		t.Fatal("a start without docker succeeded")
	}
	if p.proxyFresh {
		t.Error("the failed start counts as a renewal")
	}
}
