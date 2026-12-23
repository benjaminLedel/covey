package engines

import (
	"strings"
	"testing"
)

func TestNativeEnginesArePinned(t *testing.T) {
	for _, arch := range []string{"arm64", "amd64"} {
		r, ok := Native("claude-code", "darwin", arch)
		if !ok {
			t.Fatalf("no Claude Code for darwin/%s", arch)
		}
		if err := r.Valid(); err != nil {
			t.Error(err)
		}
		if !strings.Contains(r.URL, r.Version) {
			t.Errorf("%s: the address does not name version %s", r.URL, r.Version)
		}
		env := HostEnv(Layer{Engine: "claude-code-darwin-" + arch, Root: "/x y/l", RelExec: "package/claude"}, r)
		if env[0] != "COVEY_CLAUDE_BIN=/x y/l/package/claude" {
			t.Errorf("the adapter would not find its program: %v", env)
		}
	}
	for _, arch := range []string{"arm64", "amd64"} {
		r, ok := Native("chrome-headless-shell", "darwin", arch)
		if !ok || r.Valid() != nil || !strings.Contains(r.URL, r.Version) || r.BinaryEnv != "COVEY_BROWSER_CHROME_PATH" {
			t.Errorf("no browser for darwin/%s: %+v %v", arch, r, r.Valid())
		}
	}
	if _, ok := Native("codex", "darwin", "arm64"); ok {
		t.Error("codex has no entry")
	}
}
