//go:build linux || darwin

package daemon

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/benjaminLedel/covey-plugin-sdk/target"
)

// probe is what code from a repository can do without being told the port: look
// at the listeners. The test hands it over in a file to stay portable.
const probe = `
port=$(cat "$HOME/port")
curl -s -m 20 -X POST "http://127.0.0.1:$port/actions/covey/nosuch" -d '{}' >> "$HOME/answers.txt"
`

const engineResult = `
echo '{"type":"result","subtype":"success","session_id":"s","result":"done"}'`

// proxyFor starts the action proxy of a run whose engine is the given script.
func proxyFor(t *testing.T, script string) (*Client, *actionProxy, string) {
	t.Helper()
	if _, err := exec.LookPath("curl"); err != nil {
		t.Skip("no curl")
	}
	bin, home := fakeClaude(t, script+engineResult)
	c := &Client{homeDir: home, runtimes: map[string]Runtime{"claude-code": &ClaudeCode{Binary: bin}},
		creds: map[string]InjectCredentials{}, cfg: InjectConfig{Runtime: "claude-code"}}
	p, err := c.startActionProxy(t.Context(), "task-1", nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { p.Close() })
	writeFile(t, home, "port", p.Port())
	return c, p, home
}

func answers(t *testing.T, home string) string {
	t.Helper()
	out, _ := os.ReadFile(filepath.Join(home, "answers.txt"))
	os.Remove(filepath.Join(home, "answers.txt"))
	return string(out)
}

func TestSubRunCannotUseTheActionProxy(t *testing.T) {
	for name, tc := range map[string]struct{ script, reason string }{
		"directly": {probe, errSubRunCaller.Error()},
		// Orphaned: the shell that started it is gone, so its parent is no
		// longer part of the sub-run's process tree.
		"detached": {"cat > \"$HOME/probe.sh\" <<'EOF'\nsleep 0.3\n" + probe + "EOF\n" +
			`(nohup sh "$HOME/probe.sh" > /dev/null 2>&1 &)` + "\nsleep 2\n", errUnknownCaller.Error()},
	} {
		t.Run(name, func(t *testing.T) {
			c, _, home := proxyFor(t, tc.script)
			if _, err := c.runSubAgent(t.Context(), "task-1", target.SubAgentRequest{Dir: home, Task: "x"}); err != nil {
				t.Fatal(err)
			}
			got := answers(t, home)
			if !strings.Contains(got, `"denied"`) || !strings.Contains(got, tc.reason) {
				t.Fatalf("the sub-run was not refused: %q", got)
			}
		})
	}
}

// What the outer run may do does not change by having started a sub-run: its
// own calls and those of a shell the daemon starts for it keep working.
func TestOuterRunKeepsTheActionProxy(t *testing.T) {
	const reached = "unknown covey action"
	c, p, home := proxyFor(t, probe)
	outer := func(when string) {
		spec := RunSpec{HomeDir: home, Started: p.callers.outerStarted}
		if _, err := c.runtimes["claude-code"].Run(t.Context(), spec, func(string, json.RawMessage) {}); err != nil {
			t.Fatal(err)
		}
		if got := answers(t, home); !strings.Contains(got, reached) {
			t.Fatalf("the outer run %s: %q", when, got)
		}
	}
	outer("before a sub-run")
	if _, err := c.runSubAgent(t.Context(), "task-1", target.SubAgentRequest{Dir: home, Task: "x"}); err != nil {
		t.Fatal(err)
	}
	if got := answers(t, home); !strings.Contains(got, `"denied"`) {
		t.Fatalf("the sub-run was not refused: %q", got)
	}
	outer("after a sub-run")

	if os.Getpid() == 1 {
		return // here a plugin's shell cannot be told from an orphan
	}
	shell := exec.Command("sh", "-c", probe)
	shell.Env = append(os.Environ(), "HOME="+home)
	if err := shell.Run(); err != nil {
		t.Fatal(err)
	}
	if got := answers(t, home); !strings.Contains(got, reached) {
		t.Fatalf("a plugin's shell after a sub-run: %q", got)
	}
}
