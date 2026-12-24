package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"mime/multipart"
	"net/http"
	"net/textproto"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/google/uuid"

	"covey/internal/daemon/sharedir"
	"covey/internal/engines"
	"covey/internal/foldersync"
	"covey/internal/homestore"
	"covey/internal/runner"
)

// `covey-runner desktop` is the half of the desktop app that works while
// nobody looks (#885): it keeps shared folders in step and carries the agents
// that work on this computer. The app starts it, tells it over stdin what is
// to be, one JSON object per line, and reads over stdout how it is going. When
// stdin closes the app is gone, and so is everything started here.
//
// Tokens arrive over stdin only: arguments and environment of a process can be
// read by others on the machine.

// deskConfig is the whole wanted state. Every line replaces the one before.
type deskConfig struct {
	URL      string        `json:"url"`
	Token    string        `json:"token"` // the app's key
	StateDir string        `json:"state_dir"`
	Computer *deskComputer `json:"computer"` // nil: this computer carries no agents
	Shares   []deskShare   `json:"shares"`
}

type deskComputer struct {
	ID    uuid.UUID `json:"id"`
	OrgID uuid.UUID `json:"org_id"`
	Token string    `json:"token"`
	// Agents its owner put here. Nothing else starts, whatever the control
	// plane asks for.
	Agents       []uuid.UUID `json:"agents"`
	MaxSandboxes int         `json:"max_sandboxes"`
	Memory       string      `json:"memory"`
	CPUs         string      `json:"cpus"`
	// NoDocker: run them without Docker even where it is there.
	NoDocker bool `json:"no_docker"`
}

type deskShare struct {
	ID         string    `json:"id"`
	AgentID    uuid.UUID `json:"agent_id"`
	AgentName  string    `json:"agent_name"`
	Name       string    `json:"name"`
	Path       string    `json:"path"`
	ReadOnly   bool      `json:"read_only"`
	OnComputer bool      `json:"on_computer"`
	// Removed: take the copy back, then report it as removed.
	Removed bool `json:"removed"`
}

// deskReport is one line to the app.
type deskReport struct {
	Type  string `json:"type"` // share | computer
	ID    string `json:"id,omitempty"`
	State string `json:"state"`
	Error string `json:"error,omitempty"`
	// Way is how this computer runs its agents: docker | system (#922).
	Way string `json:"way,omitempty"`

	Files     int      `json:"files,omitempty"`
	Bytes     int64    `json:"bytes,omitempty"`
	Done      int      `json:"done,omitempty"`
	Total     int      `json:"total,omitempty"`
	Skipped   int      `json:"skipped,omitempty"`
	Conflicts []string `json:"conflicts,omitempty"`
}

type desk struct {
	log *slog.Logger

	outMu sync.Mutex
	out   *json.Encoder
	last  map[string]string

	// lock keeps a second app on the same machine from working the same
	// folders at the same time.
	lock *os.File

	mu       sync.Mutex
	cfg      deskConfig
	shares   map[string]*running
	computer *running
}

// running is a piece of work and the configuration it was started with.
type running struct {
	key  string
	stop context.CancelFunc
	done chan struct{}
}

func (r *running) end() {
	if r != nil {
		r.stop()
		<-r.done
	}
}

func runDesktop(ctx context.Context, in io.Reader, out io.Writer, log *slog.Logger) error {
	// An app started from the dock has none of the shell's PATH, and docker
	// needs its own helpers beside it.
	home, _ := os.UserHomeDir()
	os.Setenv("PATH", strings.Join([]string{os.Getenv("PATH"), "/usr/local/bin", "/opt/homebrew/bin",
		filepath.Join(home, ".docker", "bin"), "/Applications/Docker.app/Contents/Resources/bin"}, string(os.PathListSeparator)))

	d := &desk{log: log, out: json.NewEncoder(out), last: map[string]string{}, shares: map[string]*running{}}
	lines := make(chan deskConfig)
	broken := make(chan error, 1)
	go func() {
		defer close(lines)
		sc := bufio.NewScanner(in)
		sc.Buffer(nil, 4<<20)
		for sc.Scan() {
			var cfg deskConfig
			if err := json.Unmarshal(sc.Bytes(), &cfg); err != nil {
				broken <- fmt.Errorf("configuration line not readable: %w", err)
				return
			}
			select {
			case lines <- cfg:
			case <-ctx.Done():
				return
			}
		}
		broken <- sc.Err()
	}()
	defer d.apply(context.WithoutCancel(ctx), deskConfig{})
	for {
		select {
		case <-ctx.Done():
			return nil
		case cfg, ok := <-lines:
			if !ok {
				return <-broken
			}
			if err := d.hold(cfg.StateDir); err != nil {
				return err
			}
			d.apply(ctx, cfg)
		}
	}
}

func (d *desk) hold(dir string) error {
	if d.lock != nil {
		if filepath.Dir(d.lock.Name()) == dir {
			return nil
		}
		d.apply(context.Background(), deskConfig{})
		_ = d.lock.Close()
		d.lock = nil
	}
	if !filepath.IsAbs(dir) {
		return errors.New("state_dir is missing")
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	f, err := os.OpenFile(filepath.Join(dir, "lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		_ = f.Close()
		return fmt.Errorf("another covey app on this computer is already at work: %w", err)
	}
	d.lock = f
	return nil
}

func (d *desk) report(r deskReport) {
	raw, _ := json.Marshal(r)
	d.outMu.Lock()
	defer d.outMu.Unlock()
	// The same sentence every few seconds is no news.
	if key := r.Type + ":" + r.ID; d.last[key] != string(raw) {
		d.last[key] = string(raw)
		_ = d.out.Encode(r)
	}
}

// apply brings what runs in line with what is wanted, and leaves alone what
// has not changed.
func (d *desk) apply(ctx context.Context, cfg deskConfig) {
	d.mu.Lock()
	d.cfg = cfg
	d.mu.Unlock()

	want := map[string]deskShare{}
	for _, s := range cfg.Shares {
		if !s.OnComputer || s.Removed {
			want[s.ID] = s
		}
	}
	for id, r := range d.shares {
		if s, ok := want[id]; !ok || r.key != keyOf(cfg.URL, cfg.Token, s) {
			r.end()
			delete(d.shares, id)
		}
	}
	for id, s := range want {
		if d.shares[id] == nil {
			d.shares[id] = d.start(ctx, keyOf(cfg.URL, cfg.Token, s), func(ctx context.Context) { d.follow(ctx, cfg, s) })
		}
	}

	var key string
	if c := cfg.Computer; c != nil {
		// The agents and folders are looked up at each start and need no new
		// connection.
		key = keyOf(cfg.URL, cfg.StateDir, c.ID, c.OrgID, c.Token, c.MaxSandboxes, c.Memory, c.CPUs, c.NoDocker)
	}
	if d.computer != nil && d.computer.key != key {
		d.computer.end()
		d.computer = nil
	}
	if d.computer == nil && cfg.Computer != nil {
		c := *cfg.Computer
		d.computer = d.start(ctx, key, func(ctx context.Context) { d.carry(ctx, cfg, c) })
	}
	if cfg.Computer == nil {
		d.report(deskReport{Type: "computer", State: "off"})
	}
}

func keyOf(v ...any) string {
	raw, _ := json.Marshal(v)
	return string(raw)
}

func (d *desk) start(parent context.Context, key string, work func(context.Context)) *running {
	ctx, cancel := context.WithCancel(parent)
	r := &running{key: key, stop: cancel, done: make(chan struct{})}
	go func() {
		defer close(r.done)
		work(ctx)
	}()
	return r
}

// --- Folders kept in step ---

const (
	stepEvery = 8 * time.Second
	waitEvery = 30 * time.Second
)

func (d *desk) follow(ctx context.Context, cfg deskConfig, s deskShare) {
	say := func(state string, err error, res foldersync.Result) {
		r := deskReport{Type: "share", ID: s.ID, State: state, Files: res.Files, Bytes: res.Bytes,
			Skipped: len(res.Skipped), Conflicts: res.Conflicts}
		if err != nil {
			r.Error = err.Error()
		}
		d.report(r)
	}
	if !runner.ValidShareName(s.Name) {
		say("error", errors.New("this folder name cannot be used"), foldersync.Result{})
		return
	}
	if _, err := uuid.Parse(s.ID); err != nil {
		say("error", errors.New("invalid share"), foldersync.Result{})
		return
	}
	remote := &agentCopy{base: strings.TrimRight(cfg.URL, "/") + "/api/v1/agents/" + s.AgentID.String() + "/files",
		token: cfg.Token, share: s}
	f := &foldersync.Folder{Path: s.Path, ReadOnly: s.ReadOnly, AgentName: s.AgentName, Remote: remote,
		StatePath: filepath.Join(cfg.StateDir, "folders", s.ID+".json"),
		Trash:     func(file string) error { return toTrash(file, filepath.Join(cfg.StateDir, "removed")) },
		Progress: func(done, total int) {
			d.report(deskReport{Type: "share", ID: s.ID, State: "syncing", Done: done, Total: total})
		},
	}
	if s.Removed {
		for {
			err := remote.withdraw(ctx, f)
			if err == nil {
				say("removed", nil, foldersync.Result{})
				return
			}
			say("waiting", err, foldersync.Result{})
			if !pause(ctx, waitEvery) {
				return
			}
		}
	}
	say("syncing", nil, foldersync.Result{})
	for {
		res, err := f.Round(ctx)
		wait := waitEvery
		switch {
		case ctx.Err() != nil:
			return
		case err == nil:
			say("ok", nil, res)
			wait = stepEvery
			if res.Settling > 0 {
				wait = 2 * time.Second
			}
		case errors.Is(err, foldersync.ErrMissing):
			say("missing", nil, res)
		case errors.Is(err, foldersync.ErrEmptied):
			say("emptied", nil, res)
		case errors.Is(err, foldersync.ErrTooLarge):
			say("too_large", nil, res)
		case errors.Is(err, foldersync.ErrWaiting):
			say("waiting", nil, res)
		default:
			say("error", err, res)
		}
		if !pause(ctx, wait) {
			return
		}
	}
}

func pause(ctx context.Context, d time.Duration) bool {
	select {
	case <-ctx.Done():
		return false
	case <-time.After(d):
		return true
	}
}

// toTrash moves a file to the person's trash, or where there is none to a
// directory of the app's own. Never deletes.
func toTrash(file, fallback string) error {
	dir := fallback
	if home, err := os.UserHomeDir(); err == nil && runtime.GOOS == "darwin" {
		dir = filepath.Join(home, ".Trash")
	}
	err := moveInto(file, dir)
	if err != nil && dir != fallback {
		err = moveInto(file, fallback)
	}
	return err
}

func moveInto(file, dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	ext := filepath.Ext(file)
	stem := strings.TrimSuffix(filepath.Base(file), ext)
	target := filepath.Join(dir, stem+ext)
	for n := 2; ; n++ {
		if _, err := os.Lstat(target); errors.Is(err, os.ErrNotExist) {
			break
		} else if err != nil {
			return err
		}
		target = filepath.Join(dir, fmt.Sprintf("%s %d%s", stem, n, ext))
	}
	return os.Rename(file, target)
}

// agentCopy is the copy in the agent's home, over the files interface the app
// itself uses, with the person's own rights.
type agentCopy struct {
	base, token string
	share       deskShare
}

func (c *agentCopy) dir() string  { return sharedir.Root + "/" + c.share.Name }
func (c *agentCopy) note() string { return sharedir.NotesDir + "/" + c.share.Name + ".json" }

// deskClient has no overall timeout: a large file on a slow line takes as long
// as it takes. What must not hang is the wait for an answer.
var deskClient = &http.Client{
	Transport: &http.Transport{Proxy: http.ProxyFromEnvironment, ResponseHeaderTimeout: 2 * time.Minute,
		TLSHandshakeTimeout: 15 * time.Second, IdleConnTimeout: time.Minute},
	// The key goes to the instance and nowhere it points to.
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

type statusError struct {
	code int
	text string
}

func (e *statusError) Error() string { return e.text }

func (c *agentCopy) do(ctx context.Context, method, sub string, q url.Values, ctype string, body io.Reader) (*http.Response, error) {
	u := c.base + sub
	if len(q) > 0 {
		u += "?" + q.Encode()
	}
	req, err := http.NewRequestWithContext(ctx, method, u, body)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+c.token)
	if ctype != "" {
		req.Header.Set("Content-Type", ctype)
	}
	resp, err := deskClient.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		return nil, fmt.Errorf("%w: %v", foldersync.ErrWaiting, err)
	}
	if resp.StatusCode/100 != 2 {
		defer resp.Body.Close()
		raw, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		var said struct {
			Error string `json:"error"`
		}
		_ = json.Unmarshal(raw, &said)
		if said.Error == "" {
			said.Error = resp.Status
		}
		// 409 is a home that can only be read right now, 5xx a server that is
		// starting, or a home nobody holds yet: both pass.
		if resp.StatusCode == http.StatusConflict || resp.StatusCode >= 500 {
			return nil, fmt.Errorf("%w: %s", foldersync.ErrWaiting, said.Error)
		}
		return nil, &statusError{resp.StatusCode, said.Error}
	}
	return resp, nil
}

func (c *agentCopy) send(ctx context.Context, method, sub string, q url.Values, body any) error {
	var r io.Reader
	ctype := ""
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return err
		}
		r, ctype = bytes.NewReader(raw), "application/json"
	}
	resp, err := c.do(ctx, method, sub, q, ctype, r)
	if err != nil {
		return err
	}
	return resp.Body.Close()
}

type wireEntry struct {
	Path    string `json:"path"`
	Size    int64  `json:"size"`
	ModTime string `json:"mod_time"`
}

func (c *agentCopy) rel(e wireEntry) (foldersync.RemoteFile, bool) {
	rel, ok := strings.CutPrefix(e.Path, c.dir()+"/")
	return foldersync.RemoteFile{Rel: rel, Size: e.Size, ModTime: e.ModTime}, ok
}

func (c *agentCopy) Tree(ctx context.Context) ([]foldersync.RemoteFile, bool, error) {
	resp, err := c.do(ctx, http.MethodGet, "/tree", url.Values{"path": {c.dir()}}, "", nil)
	if err != nil {
		return nil, false, err
	}
	defer resp.Body.Close()
	var out struct {
		Exists   bool        `json:"exists"`
		ReadOnly bool        `json:"read_only"`
		Files    []wireEntry `json:"files"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return nil, false, err
	}
	if out.ReadOnly {
		return nil, false, foldersync.ErrWaiting
	}
	files := make([]foldersync.RemoteFile, 0, len(out.Files))
	for _, e := range out.Files {
		if f, ok := c.rel(e); ok {
			files = append(files, f)
		}
	}
	return files, out.Exists, nil
}

func (c *agentCopy) Upload(ctx context.Context, files []foldersync.Upload) ([]foldersync.RemoteFile, error) {
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	for _, f := range files {
		h := textproto.MIMEHeader{}
		h.Set("Content-Disposition", multipart.FileContentDisposition("file", f.Rel))
		h.Set("Content-Type", "application/octet-stream")
		part, err := mw.CreatePart(h)
		if err != nil {
			return nil, err
		}
		if _, err := part.Write(f.Data); err != nil {
			return nil, err
		}
	}
	if err := mw.Close(); err != nil {
		return nil, err
	}
	resp, err := c.do(ctx, http.MethodPost, "/upload", url.Values{"path": {c.dir()}, "in_step": {"1"}}, mw.FormDataContentType(), &body)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	var out struct {
		Uploaded []wireEntry `json:"uploaded"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return nil, err
	}
	var done []foldersync.RemoteFile
	for _, e := range out.Uploaded {
		if f, ok := c.rel(e); ok {
			done = append(done, f)
		}
	}
	return done, nil
}

func (c *agentCopy) Download(ctx context.Context, rel string, w io.Writer) error {
	resp, err := c.do(ctx, http.MethodGet, "/download", url.Values{"path": {c.dir() + "/" + rel}}, "", nil)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	n, err := io.Copy(w, io.LimitReader(resp.Body, foldersync.MaxFileSize+1))
	if err == nil && n > foldersync.MaxFileSize {
		return fmt.Errorf("%s is too large", rel)
	}
	return err
}

func (c *agentCopy) Delete(ctx context.Context, rel string) error {
	return c.remove(ctx, c.dir()+"/"+rel)
}

func (c *agentCopy) remove(ctx context.Context, p string) error {
	err := c.send(ctx, http.MethodDelete, "", url.Values{"path": {p}}, nil)
	var st *statusError
	if errors.As(err, &st) && st.code == http.StatusNotFound {
		return nil
	}
	return err
}

func (c *agentCopy) Move(ctx context.Context, from, to string) error {
	return c.send(ctx, http.MethodPost, "/move", nil, map[string]string{"from": c.dir() + "/" + from, "to": c.dir() + "/" + to})
}

func (c *agentCopy) Mark(ctx context.Context, n int64) error {
	raw, err := json.Marshal(sharedir.Note{Name: c.share.Name, ReadOnly: c.share.ReadOnly, Mark: n})
	if err != nil {
		return err
	}
	return c.send(ctx, http.MethodPut, "/content", nil, map[string]string{"path": c.note(), "content": string(raw)})
}

func (c *agentCopy) Marked(ctx context.Context) (int64, error) {
	resp, err := c.do(ctx, http.MethodGet, "/download", url.Values{"path": {c.note()}}, "", nil)
	var st *statusError
	if errors.As(err, &st) && st.code == http.StatusNotFound {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	var note sharedir.Note
	// A note that cannot be read says nothing: the copy is compared afresh.
	_ = json.NewDecoder(io.LimitReader(resp.Body, 4096)).Decode(&note)
	return note.Mark, nil
}

// withdraw takes the copy back, and the directory with it when nothing of the
// agent's is left in it.
func (c *agentCopy) withdraw(ctx context.Context, f *foldersync.Folder) error {
	if err := f.Withdraw(ctx); err != nil {
		return err
	}
	left, _, err := c.Tree(ctx)
	if err != nil {
		return err
	}
	if len(left) == 0 {
		if err := c.remove(ctx, c.dir()); err != nil {
			return err
		}
	}
	return c.remove(ctx, c.note())
}

// --- This computer as a place for its owner's agents ---

func (d *desk) carry(ctx context.Context, cfg deskConfig, c deskComputer) {
	for {
		way := "docker"
		if c.NoDocker || !dockerAnswers(ctx) {
			way = "system"
		}
		say := func(state string, err error) {
			r := deskReport{Type: "computer", State: state, Way: way}
			if err != nil {
				r.Error = err.Error()
			}
			d.report(r)
		}
		err := d.carryOnce(ctx, cfg, c, way, say)
		if ctx.Err() != nil {
			return
		}
		if errors.Is(err, errDockerGone) {
			continue
		}
		if err != nil {
			say("error", err)
		}
		if !pause(ctx, waitEvery) {
			return
		}
	}
}

var errDockerGone = errors.New("Docker no longer answers")

// dockerAnswers asks briefly: a Docker that hangs is none.
func dockerAnswers(ctx context.Context) bool {
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "docker", "version", "--format", "{{.Server.Version}}")
	cmd.WaitDelay = time.Second
	return cmd.Run() == nil
}

func (d *desk) carryOnce(parent context.Context, cfg deskConfig, c deskComputer, way string, say func(string, error)) error {
	ctx, cancel := context.WithCancelCause(parent)
	defer cancel(nil)
	if way == "docker" {
		// Somebody quits Docker, or it hangs: the agents go on without it.
		go func() {
			for missed := 0; pause(ctx, waitEvery); {
				if missed++; dockerAnswers(ctx) {
					missed = 0
				}
				if missed == 2 {
					cancel(errDockerGone)
				}
			}
		}()
	}
	say("connecting", nil)
	if err := runner.CheckMemoryLimit(c.Memory); err != nil {
		return err
	}
	if err := runner.CheckCPULimits(c.CPUs, "", runtime.NumCPU()); err != nil {
		return err
	}
	me, err := whoami(ctx, cfg.URL, c.Token)
	if err != nil {
		return err
	}
	work := filepath.Join(cfg.StateDir, "computer")
	if err := os.MkdirAll(work, 0o700); err != nil {
		return err
	}
	docker := &runner.Docker{
		RunnerID: me.RunnerID, Image: "covey-sandbox:latest", DataDir: work,
		Memory: c.Memory, CPUs: c.CPUs,
		Takes: d.takes, Shares: d.folders,
		Engines:     engines.NewSource(engineCatalogURL(), engines.FileCacheFor(work), d.log),
		EngineStore: &engines.Store{Dir: filepath.Join(work, "engines"), Log: d.log},
	}
	egress := defaultEgressSettings()
	if way == "system" {
		// Only this computer asks the proxy, and the daemon's own line to the
		// control plane goes through it as well: there is no other way out.
		egress.ListenAddr = "127.0.0.1:0"
		if u, err := url.Parse(cfg.URL); err == nil {
			egress.Allow = []string{u.Hostname()}
		}
	}
	closeEgress, err := wireEgress(ctx, docker, config{URL: cfg.URL, Token: c.Token, WorkDir: work, Egress: egress}, false, d.log)
	if err != nil {
		return fmt.Errorf("egress: %w", err)
	}
	if closeEgress != nil {
		defer closeEgress()
	}
	node := runner.NewNode(me.RunnerID, me.OrgID, docker, d.log)
	node.Packaged = true
	node.MaxSandboxes = c.MaxSandboxes
	node.Blobs = homestore.NewHTTPStore(cfg.URL, c.Token)
	if way == "system" {
		if err := node.UseNative(daemonProgram()); err != nil {
			d.log.Warn("no agent runs here without Docker", "err", err)
			say("no_docker", nil)
			return nil
		}
	}
	// Whoever quits the app expects the agents on this computer to stop with
	// it; what they did is in their homes here and goes up at the next start.
	defer func() {
		stop, cancel := context.WithTimeout(context.WithoutCancel(ctx), 20*time.Second)
		defer cancel()
		node.StopAll(stop)
	}()
	say("on", nil)
	err = runner.RunNode(ctx, node, cfg.URL, c.Token, 5*time.Second)
	if cause := context.Cause(ctx); errors.Is(cause, errDockerGone) {
		return errDockerGone
	}
	return err
}

// daemonProgram is coveyd, which the app carries beside this program.
func daemonProgram() string {
	if p := os.Getenv("COVEYD_BIN"); p != "" {
		return p
	}
	exe, err := os.Executable()
	if err != nil {
		return ""
	}
	return filepath.Join(filepath.Dir(exe), "coveyd")
}

func (d *desk) takes(agent uuid.UUID) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.cfg.Computer == nil {
		return false
	}
	for _, id := range d.cfg.Computer.Agents {
		if id == agent {
			return true
		}
	}
	return false
}

func (d *desk) folders(agent uuid.UUID) []runner.Share {
	d.mu.Lock()
	defer d.mu.Unlock()
	var out []runner.Share
	for _, s := range d.cfg.Shares {
		if s.OnComputer && !s.Removed && s.AgentID == agent {
			out = append(out, runner.Share{Name: s.Name, Path: s.Path, ReadOnly: s.ReadOnly})
		}
	}
	return out
}
