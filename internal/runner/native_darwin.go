//go:build darwin

package runner

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/google/uuid"

	"covey/internal/daemon/sharedir"
	"covey/internal/engines"
	"covey/internal/homestore"
	"covey/internal/sandbox"
	"covey/internal/workspace"
)

// native runs an agent as a process of this Mac, in the system's own sandbox
// (#922). It is what a person's computer without Docker has: the daemon, the
// engine and all they start see the agent's home and the shared folders, and
// of the person's own nothing (seatbelt.go).
//
// What it does not have is an image. The agent works with the tools of the
// Mac and a browser covey brings; there is no service beside it, and no limit
// on memory or cores.
type native struct {
	// d holds what both ways share: the homes, the engines, the folders, whom
	// this host takes, and the address of the egress proxy.
	d      *Docker
	coveyd string
	log    *slog.Logger

	mu    sync.Mutex
	procs map[string]*nativeProc
}

type nativeProc struct {
	cmd    *exec.Cmd
	out    *tailWriter
	done   chan struct{}
	err    error
	closer func()
}

// UseNative lets this node run its agents without Docker. coveyd is the daemon
// built for this system.
func (n *Node) UseNative(coveyd string) error {
	path, err := filepath.EvalSymlinks(coveyd)
	if err != nil {
		return fmt.Errorf("this app carries no program to run an agent with: %w", err)
	}
	if _, err := os.Stat("/usr/bin/sandbox-exec"); err != nil {
		return fmt.Errorf("this Mac has no sandbox to run an agent in: %w", err)
	}
	if n.Docker == nil || n.Docker.EgressProxyURL == "" {
		return errors.New("without the egress proxy no agent runs here")
	}
	n.Log.Info("agents run without Docker, in the sandbox of macOS — nothing goes around the egress proxy")
	n.provider = &native{d: n.Docker, coveyd: path, log: n.Log, procs: map[string]*nativeProc{}}
	return nil
}

func (p *native) dir() string { return filepath.Join(p.d.DataDir, "native") }

func (p *native) pidFile(name string) string { return filepath.Join(p.dir(), name+".pid") }

func (p *native) Start(ctx context.Context, spec StartSandbox) (string, []sandbox.ServiceRun, error) {
	if p.d.Takes != nil && !p.d.Takes(spec.AgentID) {
		return "", nil, errors.New("this computer does not carry this agent — its owner has not put it here")
	}
	if len(spec.Services) > 0 {
		return "", nil, errNativeServices
	}
	name := containerName(spec.AgentID.String())
	_ = p.Stop(ctx, name)

	home, temp := p.d.homePath(spec.AgentID.String()), filepath.Join(p.dir(), spec.AgentID.String(), "tmp")
	_ = os.RemoveAll(temp)
	for _, dir := range []string{home, temp} {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			return "", nil, err
		}
	}
	paths := seatbeltPaths{Programs: []string{p.coveyd}}
	var err error
	if paths.Home, err = filepath.EvalSymlinks(home); err != nil {
		return "", nil, err
	}
	if paths.Temp, err = filepath.EvalSymlinks(temp); err != nil {
		return "", nil, err
	}

	env := []string{"HOME=" + paths.Home, "COVEY_HOME=" + paths.Home, "TMPDIR=" + paths.Temp,
		"CLAUDE_CODE_TMPDIR=" + paths.Temp, "USER=agent", "LOGNAME=agent", "SHELL=/bin/zsh", "LANG=en_US.UTF-8",
		"PATH=" + paths.Home + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"}
	engineEnv, root, err := p.engine(ctx, spec)
	if err != nil {
		return "", nil, err
	}
	env = append(env, engineEnv...)
	if root != "" {
		paths.Programs = append(paths.Programs, root)
	}

	workplace := nativeWorkplace
	if spec.Browser {
		if browserEnv, root, err := p.browser(ctx, spec); err != nil {
			// The agent has other work than the web: it starts, and its
			// workplace says that there is no browser.
			p.log.Warn("no browser for this agent", "agent", spec.AgentID, "err", err)
		} else {
			env = append(env, browserEnv...)
			paths.Browser = root
			workplace = nativeWorkplaceBrowser
		}
	}

	var shares []Share
	if p.d.Shares != nil {
		shares = p.d.Shares(spec.AgentID)
	}
	if paths.Shares, err = linkShares(paths.Home, shares); err != nil {
		return "", nil, err
	}
	if len(shares) > 0 {
		var notes []sharedir.Note
		for _, s := range paths.Shares {
			notes = append(notes, sharedir.Note{Name: s.Name, ReadOnly: s.ReadOnly, OnComputer: true})
		}
		raw, err := json.Marshal(notes)
		if err != nil {
			return "", nil, err
		}
		env = append(env, sharedir.Env+"="+string(raw))
	}

	place := filepath.Join(paths.Temp, "workplace.json")
	if err := os.WriteFile(place, []byte(workplace), 0o600); err != nil {
		return "", nil, err
	}
	env = append(env, "COVEY_WORKPLACE_FILE="+place)

	proxy, err := url.Parse(p.d.EgressProxyURL)
	if err != nil {
		return "", nil, err
	}
	proxy.Host = "127.0.0.1:" + proxy.Port()
	for _, e := range proxyEnvVars(egressURLWithCreds(proxy.String(), spec.AgentID.String(), spec.EgressToken), "localhost,127.0.0.1,::1") {
		env = append(env, e)
	}
	ws, closer, err := reachable(spec.Env["COVEY_WS_URL"])
	if err != nil {
		return "", nil, err
	}
	for k, v := range spec.Env {
		switch k {
		case "COVEY_WS_URL":
			v = ws
		case workspace.EngineURLEnv:
			v = sameHost(v, spec.Env["COVEY_WS_URL"], ws)
		}
		env = append(env, k+"="+v)
	}

	profile, err := seatbeltProfile(paths)
	if err != nil {
		closer()
		return "", nil, err
	}
	// The process outlives the request that started it.
	cmd := exec.Command("/usr/bin/sandbox-exec", "-p", profile, p.coveyd) // #nosec G204 -- our own daemon, no shell
	cmd.Dir, cmd.Env = paths.Home, env
	proc := &nativeProc{cmd: cmd, out: &tailWriter{}, done: make(chan struct{}), closer: closer}
	cmd.Stdout, cmd.Stderr = proc.out, proc.out
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	// A program the agent left running holds the output open; its end is not
	// waited for.
	cmd.WaitDelay = 2 * time.Second
	if err := cmd.Start(); err != nil {
		closer()
		return "", nil, fmt.Errorf("starting the agent on this computer: %w", err)
	}
	p.mu.Lock()
	p.procs[name] = proc
	p.mu.Unlock()
	if err := os.WriteFile(p.pidFile(name), []byte(strconv.Itoa(cmd.Process.Pid)), 0o600); err != nil {
		_ = p.Stop(ctx, name)
		return "", nil, err
	}
	go func() {
		proc.err = cmd.Wait()
		closer()
		// Whatever is left of its group goes with it.
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		close(proc.done)
	}()
	return name, nil, nil
}

// engine is the program the agent thinks with, installed on this computer from
// a pinned release. The person's own installation is not used: it is updated
// behind covey's back, and it lies among their files.
func (p *native) engine(ctx context.Context, spec StartSandbox) (env []string, root string, err error) {
	if spec.Engine == "" || spec.Engine == "mock" {
		return nil, "", nil
	}
	name := spec.Engine
	if name == "educa-ai" {
		name = "claude-code" // the same program with another address
	}
	r, ok := engines.Native(name, runtime.GOOS, runtime.GOARCH)
	if !ok && p.d.Engines != nil && p.d.Engines.Enabled() {
		// A single script runs anywhere its interpreter is; an archive or a
		// package of the catalogue is made for the images.
		if r, ok = p.d.catalogueRelease(ctx, spec.Engine); ok && r.Kind != engines.KindFile {
			ok = false
		}
	}
	if !ok || p.d.EngineStore == nil {
		return nil, "", fmt.Errorf("the runtime %s works on this computer only with Docker — start Docker, or let the agent work in the cloud", spec.Engine)
	}
	for _, need := range r.Requires {
		if strings.HasPrefix(need, "node") && !nodeThere() {
			return nil, "", fmt.Errorf("the runtime %s needs Node.js on this computer (%s)", spec.Engine, need)
		}
	}
	layer, err := p.d.EngineStore.EnsureWatched(ctx, r, engines.Auth{Secret: spec.EngineAuth, Missing: spec.EngineAuthMissing}, spec.EngineWatch)
	if err != nil {
		return nil, "", fmt.Errorf("engine %s: %w", spec.Engine, err)
	}
	if layer.Root, err = filepath.EvalSymlinks(layer.Root); err != nil {
		return nil, "", err
	}
	return engines.HostEnv(layer, r), layer.Root, nil
}

// browser is a Chrome without a window, from a release pinned like the engine.
// The person's own browser stays out of it: it is signed in as them, and it
// wants more of the system than the sandbox gives.
func (p *native) browser(ctx context.Context, spec StartSandbox) (env []string, root string, err error) {
	r, ok := engines.Native("chrome-headless-shell", runtime.GOOS, runtime.GOARCH)
	if !ok || p.d.EngineStore == nil {
		return nil, "", errors.New("there is no browser for this computer")
	}
	layer, err := p.d.EngineStore.EnsureWatched(ctx, r, engines.Auth{}, spec.EngineWatch)
	if err != nil {
		return nil, "", err
	}
	if layer.Root, err = filepath.EvalSymlinks(layer.Root); err != nil {
		return nil, "", err
	}
	return engines.HostEnv(layer, r), layer.Root, nil
}

func nodeThere() bool {
	for _, p := range []string{"/opt/homebrew/bin/node", "/usr/local/bin/node"} {
		if _, err := os.Stat(p); err == nil {
			return true
		}
	}
	return false
}

// linkShares puts the folders under ~/shared, as links: there are no mounts
// without a container. It works beneath the home's own root, because the agent
// writes in there and could have put a link in the way.
func linkShares(home string, shares []Share) ([]Share, error) {
	root, err := os.OpenRoot(home)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	dropShareLinks(root)
	if len(shares) == 0 {
		return nil, nil
	}
	if info, err := root.Lstat(sharedir.Root); err == nil && !info.IsDir() {
		if err := root.Remove(sharedir.Root); err != nil {
			return nil, err
		}
	}
	if err := root.MkdirAll(sharedir.Root, 0o755); err != nil {
		return nil, err
	}
	var out []Share
	for _, s := range shares {
		if !ValidShareName(s.Name) {
			return nil, fmt.Errorf("the shared folder %q has a name that cannot be used", s.Name)
		}
		real, err := filepath.EvalSymlinks(s.Path)
		info, statErr := os.Stat(s.Path)
		if err != nil || statErr != nil || !info.IsDir() || !filepath.IsAbs(real) {
			return nil, fmt.Errorf("the shared folder %q is not there right now", s.Name)
		}
		at := filepath.Join(sharedir.Root, s.Name)
		if err := root.Remove(at); err != nil && !errors.Is(err, os.ErrNotExist) {
			// Something of the agent's lies there under the folder's name, as
			// it would beneath a mount. It is kept, beside it.
			if err := root.Rename(at, at+" "+time.Now().Format("2006-01-02 150405")); err != nil {
				return nil, fmt.Errorf("the shared folder %q: %w", s.Name, err)
			}
		}
		if err := root.Symlink(real, at); err != nil {
			return nil, fmt.Errorf("the shared folder %q: %w", s.Name, err)
		}
		out = append(out, Share{Name: s.Name, Path: real, ReadOnly: s.ReadOnly})
	}
	return out, nil
}

// dropShareLinks takes the links back. They name places on this computer, and
// a home that is written to covey does not say where a person keeps things.
func dropShareLinks(root *os.Root) {
	dir, err := root.Open(sharedir.Root)
	if err != nil {
		return
	}
	defer dir.Close()
	entries, _ := dir.ReadDir(-1)
	for _, e := range entries {
		if e.Type()&os.ModeSymlink != 0 {
			_ = root.Remove(filepath.Join(sharedir.Root, e.Name()))
		}
	}
}

// homeExcludes are the links again, for a home written while its agent works.
func (p *native) homeExcludes(home string) homestore.Excludes {
	entries, _ := os.ReadDir(filepath.Join(home, sharedir.Root))
	var out homestore.Excludes
	for _, e := range entries {
		if e.Type()&os.ModeSymlink != 0 {
			out = append(out, sharedir.Root+"/"+e.Name())
		}
	}
	return out
}

// reachable is the address the daemon dials. Over TLS it goes through the
// egress proxy like everything else, and an instance on this computer is
// reached directly. One that speaks plain HTTP elsewhere, in a home network,
// gets a line of its own: the proxy passes no upgrade on.
func reachable(ws string) (string, func(), error) {
	none := func() {}
	u, err := url.Parse(ws)
	if err != nil {
		return "", none, err
	}
	ip := net.ParseIP(u.Hostname())
	if u.Scheme != "ws" || u.Hostname() == "localhost" || ip != nil && ip.IsLoopback() {
		return ws, none, nil
	}
	target := u.Host
	if u.Port() == "" {
		target = net.JoinHostPort(u.Hostname(), "80")
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return "", none, err
	}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				up, err := net.DialTimeout("tcp", target, 15*time.Second)
				if err != nil {
					return
				}
				defer up.Close()
				go func() { _, _ = io.Copy(up, c); _ = up.Close() }()
				_, _ = io.Copy(c, up)
			}()
		}
	}()
	u.Host = l.Addr().String()
	return u.String(), func() { _ = l.Close() }, nil
}

// sameHost sends another address of the control plane the way its socket goes.
// An address elsewhere stays what it is.
func sameHost(addr, was, now string) string {
	a, err1 := url.Parse(addr)
	w, err2 := url.Parse(was)
	n, err3 := url.Parse(now)
	if err1 != nil || err2 != nil || err3 != nil || a.Host != w.Host {
		return addr
	}
	a.Host = n.Host
	return a.String()
}

func (p *native) proc(name string) *nativeProc {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.procs[name]
}

func (p *native) Stop(ctx context.Context, name string) error {
	proc := p.proc(name)
	if proc == nil {
		return nil
	}
	pid := proc.cmd.Process.Pid
	// Asked for before the daemon goes: afterwards its children belong to
	// nobody, and one that left the group would stay.
	family := descendants(pid)
	_ = syscall.Kill(pid, syscall.SIGTERM)
	select {
	case <-proc.done:
	case <-time.After(5 * time.Second):
		_ = syscall.Kill(-pid, syscall.SIGKILL)
		<-proc.done
	}
	for _, child := range family {
		_ = syscall.Kill(child, syscall.SIGKILL)
	}
	p.forget(name, proc)
	return nil
}

func (p *native) forget(name string, proc *nativeProc) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.procs[name] != proc {
		return
	}
	delete(p.procs, name)
	_ = os.Remove(p.pidFile(name))
	if id, ok := agentIDFromContainer(name); ok {
		if root, err := os.OpenRoot(p.d.homePath(id.String())); err == nil {
			dropShareLinks(root)
			_ = root.Close()
		}
		_ = os.RemoveAll(filepath.Join(p.dir(), id.String()))
	}
}

func (p *native) Wait(ctx context.Context, name string) string {
	proc := p.proc(name)
	if proc == nil {
		return "the agent's process is gone"
	}
	select {
	case <-ctx.Done():
		return ""
	case <-proc.done:
	}
	how := "exit 0"
	if proc.err != nil {
		how = proc.err.Error()
	}
	p.forget(name, proc)
	return "sandbox ended by itself (" + how + ")" + proc.out.tail()
}

// Running finds nothing to take over, and ends what a predecessor that was
// killed left behind: a process nobody watches, with a key in its hands.
func (p *native) Running(context.Context) ([]RunningSandbox, error) {
	files, _ := filepath.Glob(filepath.Join(p.dir(), "*.pid"))
	for _, f := range files {
		name := strings.TrimSuffix(filepath.Base(f), ".pid")
		if p.proc(name) != nil {
			continue
		}
		raw, _ := os.ReadFile(f)
		pid, err := strconv.Atoi(strings.TrimSpace(string(raw)))
		// The number may be somebody else's by now.
		if err == nil && pid > 1 && commandOf(pid) == p.coveyd {
			for _, child := range append(descendants(pid), pid) {
				_ = syscall.Kill(child, syscall.SIGKILL)
			}
			_ = syscall.Kill(-pid, syscall.SIGKILL)
		}
		_ = os.Remove(f)
	}
	var out []RunningSandbox
	p.mu.Lock()
	defer p.mu.Unlock()
	for name := range p.procs {
		if id, ok := agentIDFromContainer(name); ok {
			out = append(out, RunningSandbox{AgentID: id, Container: name})
		}
	}
	return out, nil
}

func commandOf(pid int) string {
	out, _ := exec.Command("/bin/ps", "-o", "comm=", "-p", strconv.Itoa(pid)).Output() // #nosec G204 -- a number
	return strings.TrimSpace(string(out))
}

// descendants are the processes below pid.
func descendants(pid int) []int {
	out, err := exec.Command("/bin/ps", "-axo", "pid=,ppid=").Output()
	if err != nil {
		return nil
	}
	below := map[int][]int{}
	for _, line := range strings.Split(string(out), "\n") {
		var child, parent int
		if n, _ := fmt.Sscan(line, &child, &parent); n == 2 {
			below[parent] = append(below[parent], child)
		}
	}
	found := append([]int(nil), below[pid]...)
	for i := 0; i < len(found); i++ {
		found = append(found, below[found[i]]...)
	}
	return found
}

var errNativeServices = errors.New("services beside an agent (a database, a queue) need Docker on this computer")

func (p *native) AddServices(_ context.Context, _ uuid.UUID, _ string, services []sandbox.Service) ([]sandbox.ServiceRun, error) {
	if len(services) == 0 {
		return nil, nil
	}
	return nil, errNativeServices
}

// There are no images here: none is missing, and none is fetched.
func (p *native) Check(_ context.Context, req Check) ([]string, map[string]bool) {
	present := map[string]bool{}
	for _, image := range req.Report {
		present[image] = false
	}
	return nil, present
}
func (p *native) Pull(context.Context, string) (string, error) { return "", errNativeImage }
func (p *native) PullWatched(context.Context, string, func(PullProgress)) (string, error) {
	return "", errNativeImage
}
func (p *native) HasImage(context.Context, string) bool    { return true }
func (p *native) imageIDOf(context.Context, string) string { return "" }
func (p *native) workDir() string                          { return p.d.DataDir }
func (p *native) imageless()                               {}

var errNativeImage = errors.New("this computer runs its agents without Docker and holds no images")

// tailWriter keeps the last of what a process says.
type tailWriter struct {
	mu  sync.Mutex
	buf []byte
}

func (t *tailWriter) Write(b []byte) (int, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.buf = append(t.buf, b...)
	if over := len(t.buf) - logTailBytes; over > 0 {
		t.buf = append([]byte(nil), t.buf[over:]...)
	}
	return len(b), nil
}

func (t *tailWriter) tail() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	text := strings.TrimSpace(strings.ToValidUTF8(string(t.buf), ""))
	if text == "" {
		return ""
	}
	return " — its last output: " + text
}

// nativeWorkplace tells the agent where it is; what an image says in
// /etc/covey/workplace.json.
var nativeWorkplaceBrowser = strings.Replace(nativeWorkplace, "There is no browser here. ", "", 1)

const nativeWorkplace = `{
  "profile": "a person's Mac",
  "summary": "You work directly on the Mac of a person you work for, in a sandbox: you see your home and the folders shared with you, and nothing else of theirs.",
  "tools": [
    {"name": "zsh, the macOS command line tools"},
    {"name": "git and python3", "note": "where the Mac has Apple's developer tools"}
  ],
  "notes": [
    "This is macOS, not Linux: no apt, BSD versions of sed, date and stat. Programs in your home that were built for Linux do not run here.",
    "There is no browser here. Write temporary files to $TMPDIR, /tmp is closed.",
    "\"Operation not permitted\" means the sandbox does not allow it. Do not look for a way around it, say what you would need."
  ]
}`
