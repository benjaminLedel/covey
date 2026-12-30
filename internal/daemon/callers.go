package daemon

import (
	"errors"
	"net"
	"net/http"
	"os"
	"strconv"
	"sync"
)

// callers decides who may use one run's action proxy.
//
// The proxy is a loopback port, and a loopback port has no owner: whatever runs
// in the sandbox can find it by looking at the listeners. Not telling a sub-run
// the port therefore kept it from nothing. The sub-run executes what a
// repository brings along (hooks, MCP servers), and must not act under the
// commissioning agent's accesses.
//
// A token in the outer run's environment would not help: both runs are the same
// user, and a process reads the environment of another one of its user. So the
// proxy looks at the process behind the connection instead.
//
// It looks only once the run has started a sub-run. Until then everything in
// the sandbox belongs to the outer run, and nothing is refused.
type callers struct {
	mu sync.Mutex
	// outer and subs are the runtime processes of the two kinds of run. Neither
	// is ever removed: what a finished sub-run left behind is still its own.
	outer, subs map[int]bool
	// starting counts sub-runs whose process is not known yet.
	starting int
	guarded  bool
}

var errSubRunCaller = errors.New("a sub-run has no access to target systems — " +
	"write what is needed into your report, the commissioning agent does it")

var errUnknownCaller = errors.New("since this run has started a sub-run, only processes that " +
	"belong to the outer run may call actions, and this one cannot be placed (is it detached " +
	"from the shell that started it?) — make the call directly")

func (c *callers) outerStarted(pid int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.outer == nil {
		c.outer = map[int]bool{}
	}
	c.outer[pid] = true
}

// subRun announces a sub-run. started names its process (a run may have more
// than one, see summarize), done says that no further one follows.
func (c *callers) subRun() (started func(pid int), done func()) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.guarded = true
	c.starting++
	var once sync.Once
	settle := func() { once.Do(func() { c.starting-- }) }
	started = func(pid int) {
		c.mu.Lock()
		defer c.mu.Unlock()
		if c.subs == nil {
			c.subs = map[int]bool{}
		}
		c.subs[pid] = true
		settle()
	}
	done = func() {
		c.mu.Lock()
		defer c.mu.Unlock()
		settle()
	}
	return started, done
}

func (c *callers) isGuarded() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.guarded
}

// judge places one process by its ancestors, nearest first and itself included.
func (c *callers) judge(chain []int, self int) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	for i, pid := range chain {
		switch {
		case c.subs[pid]:
			return errSubRunCaller
		case c.outer[pid]:
			return nil
		case pid == self:
			// The daemon itself, or a shell one of its plugins started (dev).
			// As PID 1 it also inherits every orphan, a sub-run's too, and the
			// two look the same.
			if i == 0 || (self != 1 && c.starting == 0) {
				return nil
			}
			return errUnknownCaller
		}
	}
	return errUnknownCaller
}

// check places the process behind a request. Fail-closed: a caller that cannot
// be determined is refused.
func (c *callers) check(r *http.Request, port int) error {
	if !c.isGuarded() || !callersKnown {
		return nil
	}
	_, p, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return errUnknownCaller
	}
	peer, err := strconv.Atoi(p)
	if err != nil {
		return errUnknownCaller
	}
	pids := socketOwners(peer, port)
	if len(pids) == 0 {
		return errUnknownCaller
	}
	// A socket can be held by several processes (inherited over fork). Every one
	// of them has to belong here.
	for _, pid := range pids {
		if err := c.judge(ancestors(pid), os.Getpid()); err != nil {
			return err
		}
	}
	return nil
}

// only puts the check in front of every route of the proxy.
func (p *actionProxy) only(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if err := p.callers.check(r, p.ln.Addr().(*net.TCPAddr).Port); err != nil {
			if p.client.log != nil {
				p.client.log.Warn("action refused", "task", p.taskID, "path", r.URL.Path, "reason", err)
			}
			writeJSON(w, map[string]string{"status": "denied", "reason": err.Error()})
			return
		}
		next.ServeHTTP(w, r)
	})
}

// ancestors is a process and everything above it, nearest first.
func ancestors(pid int) []int {
	var chain []int
	for len(chain) < 256 && pid > 0 {
		chain = append(chain, pid)
		next := parentOf(pid)
		if next == pid {
			break
		}
		pid = next
	}
	return chain
}
