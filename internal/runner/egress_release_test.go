package runner

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// segmentDocker is a docker that notes what is removed and says whether a
// sandbox is there.
func segmentDocker(t *testing.T) (p *Docker, dir string) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("the fake binary is a shell script")
	}
	dir = t.TempDir()
	fake := filepath.Join(dir, "docker")
	script := `#!/bin/sh
case "$1" in
ps) cat "` + dir + `/sandboxes" 2>/dev/null ;;
rm|network) echo "$@" >> "` + dir + `/log" ;;
esac
exit 0
`
	if err := os.WriteFile(fake, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return &Docker{RunnerID: uuid.New(), DockerBin: fake, EgressIsolation: "network"}, dir
}

func removed(t *testing.T, dir string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(dir, "log"))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return string(b)
}

// The network and the proxy go with the runner's last sandbox (#1012).
func TestTheLastSandboxTakesTheSegmentWithIt(t *testing.T) {
	p, dir := segmentDocker(t)
	if err := p.Stop(context.Background(), containerName(uuid.NewString())); err != nil {
		t.Fatal(err)
	}
	log := removed(t, dir)
	for _, want := range []string{"rm -f " + egressProxyNameFor(p.RunnerID), "network rm " + egressNetworkFor(p.RunnerID)} {
		if !strings.Contains(log, want) {
			t.Errorf("not done: %q\n%s", want, log)
		}
	}
}

func TestTheSegmentStaysWhileSomebodyNeedsIt(t *testing.T) {
	t.Run("another sandbox", func(t *testing.T) {
		p, dir := segmentDocker(t)
		if err := os.WriteFile(filepath.Join(dir, "sandboxes"), []byte("abc123\n"), 0o644); err != nil {
			t.Fatal(err)
		}
		p.ReleaseSegment(context.Background())
		if log := removed(t, dir); log != "" {
			t.Errorf("removed under a running sandbox:\n%s", log)
		}
	})
	t.Run("one that is starting", func(t *testing.T) {
		p, dir := segmentDocker(t)
		p.beginSegment()
		p.ReleaseSegment(context.Background())
		if log := removed(t, dir); log != "" {
			t.Errorf("removed under a starting sandbox:\n%s", log)
		}
		// Its start failed: then nobody is left.
		p.leaveSegment(context.Background())
		if log := removed(t, dir); !strings.Contains(log, "network rm") {
			t.Errorf("a failed start left the segment behind:\n%s", log)
		}
	})
	t.Run("not the hard level", func(t *testing.T) {
		p, dir := segmentDocker(t)
		p.EgressIsolation = "proxy"
		p.ReleaseSegment(context.Background())
		if log := removed(t, dir); log != "" {
			t.Errorf("removed without a segment of its own:\n%s", log)
		}
	})
}
