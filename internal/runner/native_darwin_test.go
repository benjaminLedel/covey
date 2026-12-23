//go:build darwin

package runner

import (
	"context"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/sandbox"
)

// nativeHost is a node without Docker whose daemon is a shell script.
func nativeHost(t *testing.T, script string, shares ...Share) (*Node, uuid.UUID) {
	t.Helper()
	dir := t.TempDir()
	bin := filepath.Join(dir, "bin", "coveyd")
	if err := os.MkdirAll(filepath.Dir(bin), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(bin, []byte("#!/bin/sh\n"+script+"\n"), 0o755); err != nil { // #nosec G306 -- a program
		t.Fatal(err)
	}
	d := &Docker{DataDir: filepath.Join(dir, "a person's data"), EgressProxyURL: "http://host.docker.internal:1",
		Shares: func(uuid.UUID) []Share { return shares }}
	n := NewNode(uuid.New(), uuid.New(), d, nil)
	if err := n.UseNative(bin); err != nil {
		t.Fatal(err)
	}
	return n, uuid.New()
}

func ended(t *testing.T, n *Node, agent uuid.UUID, env map[string]string) string {
	t.Helper()
	name, _, err := n.provider.Start(t.Context(), StartSandbox{AgentID: agent, Env: env, EgressToken: "tok"})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	return n.provider.Wait(ctx, name)
}

// What the sandbox is for: the agent has its home and what is shared, and
// nothing else of the person's.
func TestNativeAgentSeesItsHomeAndTheSharedFolders(t *testing.T) {
	outside := t.TempDir()
	read, write := filepath.Join(outside, "to read"), filepath.Join(outside, "to write")
	for _, dir := range []string{read, write} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for path, text := range map[string]string{filepath.Join(outside, "private.txt"): "PRIVATE", filepath.Join(read, "a.txt"): "GIVEN"} {
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	// A key of the person's, in the environment of a program of theirs.
	t.Setenv("PERSONS_KEY", "PRIVATE")
	n, agent := nativeHost(t, `
echo mine > "$HOME/mine"
cat "$OUTSIDE/private.txt" && echo LEAK-file
ls "$OUTSIDE" && echo LEAK-listing
ls "$REAL_HOME" && echo LEAK-home
cat "$HOME/shared/to read/a.txt"
echo x > "$HOME/shared/to read/b.txt" && echo LEAK-write
echo done > "$HOME/shared/to write/out.txt"
ln -s "$OUTSIDE/private.txt" "$HOME/link" && cat "$HOME/link" && echo LEAK-link
echo x > /tmp/covey-native-test && echo LEAK-tmp
[ -n "$PERSONS_KEY" ] && echo LEAK-env
/usr/bin/open -a Calculator && echo LEAK-open
/usr/bin/curl -s -m 5 --noproxy '*' https://1.1.1.1 && echo LEAK-net
echo "proxy=$HTTPS_PROXY"
exit 3`, Share{Name: "to read", Path: read, ReadOnly: true}, Share{Name: "to write", Path: write})
	real, _ := os.UserHomeDir()
	said := ended(t, n, agent, map[string]string{"OUTSIDE": outside, "REAL_HOME": real})
	if strings.Contains(said, "LEAK") || strings.Contains(said, "PRIVATE") {
		t.Errorf("the agent reached what is not its own: %s", said)
	}
	for _, want := range []string{"GIVEN", "exit status 3", "proxy=http://" + agent.String() + ":tok@127.0.0.1:1"} {
		if !strings.Contains(said, want) {
			t.Errorf("missing %q in: %s", want, said)
		}
	}
	if raw, _ := os.ReadFile(filepath.Join(write, "out.txt")); strings.TrimSpace(string(raw)) != "done" {
		t.Error("nothing arrived in the folder it may write to")
	}
	home, _, _ := n.Docker.AgentHome(agent)
	if _, err := os.Stat(filepath.Join(home, "mine")); err != nil {
		t.Error("its home did not stay")
	}
	if _, err := os.Lstat(filepath.Join(home, "shared", "to read")); err == nil {
		t.Error("the link to the person's folder stayed in the home")
	}
}

func TestNativeHomeKeepsPathsOfTheComputerOut(t *testing.T) {
	folder := t.TempDir()
	n, agent := nativeHost(t, `sleep 30`, Share{Name: "Work", Path: folder})
	home, _, _ := n.Docker.AgentHome(agent)
	// Something of the agent's under the folder's name is kept.
	if err := os.MkdirAll(filepath.Join(home, "shared", "Work"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, "shared", "Work", "old"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	name, _, err := n.provider.Start(t.Context(), StartSandbox{AgentID: agent})
	if err != nil {
		t.Fatal(err)
	}
	if got := n.excludes(home, []string{"x"}); strings.Join(got, ",") != "x,shared/Work" {
		t.Errorf("excluded: %v", got)
	}
	if kept, _ := filepath.Glob(filepath.Join(home, "shared", "Work *", "old")); len(kept) != 1 {
		t.Error("the agent's own directory is gone")
	}
	if err := n.provider.Stop(t.Context(), name); err != nil {
		t.Fatal(err)
	}
}

// A home whose "shared" the agent made a link must not lead covey elsewhere.
func TestNativeLinksStayInTheHome(t *testing.T) {
	folder, elsewhere := t.TempDir(), t.TempDir()
	n, agent := nativeHost(t, `sleep 30`, Share{Name: "Work", Path: folder})
	home, _, _ := n.Docker.AgentHome(agent)
	if err := os.MkdirAll(home, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, filepath.Join(home, "shared")); err != nil {
		t.Fatal(err)
	}
	name, _, err := n.provider.Start(t.Context(), StartSandbox{AgentID: agent})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = n.provider.Stop(t.Context(), name) }()
	if left, _ := os.ReadDir(elsewhere); len(left) != 0 {
		t.Error("the link was followed out of the home")
	}
}

func TestNativeStopEndsEverythingTheAgentStarted(t *testing.T) {
	n, agent := nativeHost(t, `
/usr/bin/perl -e 'use POSIX; POSIX::setsid(); open(F, ">", "$ENV{HOME}/pid"); print F $$; close F; sleep 60' &
trap '' TERM
while :; do sleep 1; done`)
	name, _, err := n.provider.Start(t.Context(), StartSandbox{AgentID: agent})
	if err != nil {
		t.Fatal(err)
	}
	home, _, _ := n.Docker.AgentHome(agent)
	var pid string
	for range 100 {
		if raw, _ := os.ReadFile(filepath.Join(home, "pid")); len(raw) > 0 {
			pid = string(raw)
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if pid == "" {
		t.Fatal("the child did not start")
	}
	if err := n.provider.Stop(t.Context(), name); err != nil {
		t.Fatal(err)
	}
	for range 40 {
		if err := exec.Command("/bin/ps", "-p", pid).Run(); err != nil {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Error("a program of the agent's outlived it")
}

func TestNativeRefusesWhatNeedsDocker(t *testing.T) {
	n, agent := nativeHost(t, `sleep 1`)
	if _, _, err := n.provider.Start(t.Context(), StartSandbox{AgentID: agent, Services: []sandbox.Service{{Name: "db"}}}); err == nil || !strings.Contains(err.Error(), "Docker") {
		t.Errorf("services: %v", err)
	}
	if _, _, err := n.provider.Start(t.Context(), StartSandbox{AgentID: agent, Engine: "codex"}); err == nil || !strings.Contains(err.Error(), "Docker") {
		t.Errorf("codex: %v", err)
	}
	n.Docker.Takes = func(uuid.UUID) bool { return false }
	if _, _, err := n.provider.Start(t.Context(), StartSandbox{AgentID: agent}); err == nil {
		t.Error("an agent nobody put here was started")
	}
}

func TestReachableGivesPlainHTTPALineOfItsOwn(t *testing.T) {
	for _, same := range []string{"wss://covey.example/ws", "ws://127.0.0.1:8494/ws", "ws://localhost/ws"} {
		got, end, err := reachable(same)
		if err != nil || got != same {
			t.Errorf("%s became %s (%v)", same, got, err)
		}
		end()
	}
	l, err := net.Listen("tcp", ":0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go func() {
		if c, err := l.Accept(); err == nil {
			_, _ = io.WriteString(c, "hello")
			_ = c.Close()
		}
	}()
	host, err := os.Hostname()
	if err != nil {
		t.Skip(err)
	}
	_, port, _ := net.SplitHostPort(l.Addr().String())
	got, end, err := reachable("ws://" + net.JoinHostPort(host, port) + "/ws")
	if err != nil {
		t.Fatal(err)
	}
	defer end()
	if !strings.HasPrefix(got, "ws://127.0.0.1:") || !strings.HasSuffix(got, "/ws") {
		t.Fatalf("got %s", got)
	}
	c, err := net.Dial("tcp", strings.TrimSuffix(strings.TrimPrefix(got, "ws://"), "/ws"))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if raw, _ := io.ReadAll(c); string(raw) != "hello" {
		t.Errorf("the line carries %q", raw)
	}
}
