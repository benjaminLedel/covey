package orchestrator

import (
	"context"
	"errors"
	"net/url"
	"sync"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/backlog"
	"covey/internal/daemon"
	"covey/internal/observability"
)

// The live browser (#887), control-plane side: a person looks at the page an
// agent has open, holds the agent's browser still, or acts on the page
// themselves. Who may is decided in httpapi before anything arrives here.
//
// Pictures are asked for one by one while somebody watches, and passed on. What
// is kept is that somebody took the browser and gave it back, and the last page
// the agent itself was on (lastpage.go).

// The modes of an agent's browser.
const (
	BrowserAgent  = "agent"  // the agent has it
	BrowserPaused = "paused" // a person holds the agent's actions back
	BrowserTaken  = "taken"  // a person acts on the page
)

var (
	// A takeover ends when the person has not been seen for takenLease: the
	// tab was closed, the phone put away. A pause may outlast a longer look
	// elsewhere, but it ends as well — nothing stands still for good because
	// somebody went home.
	takenLease  = 60 * time.Second
	pausedLease = 10 * time.Minute
	holdRenews  = 10 * time.Second
	browserWait = 6 * time.Second

	// After the work the browser stays for whoever is looking at it (#954).
	// lingerFor without anybody doing anything in it, usedFor after the last
	// act, and never longer than unseenFor after the last look.
	lingerFor = 5 * time.Minute
	usedFor   = 10 * time.Minute
	unseenFor = 45 * time.Second
	// handFor: how long the page stays for a person the agent has asked to its
	// browser (#959). Afterwards the browser can still be opened by hand.
	handFor = 30 * time.Minute
	// openFor is how long opening it may take, an image to fetch included.
	openFor = 5 * time.Minute
	// fitHeld: another window decides the size of the page once this one has
	// not asked for that long.
	fitHeld = 1500 * time.Millisecond
)

const (
	// The daemon's own end of a hold, renewed every holdRenews.
	holdSecs = 30
	// frameShared: two people watching the same page look at one picture.
	frameShared = 250 * time.Millisecond
	// silentFor: a daemon that did not know the question is not asked again
	// for this long.
	silentFor    = time.Minute
	maxFrameSide = 1600
)

var (
	// ErrBrowserTaken: somebody else has the browser.
	ErrBrowserTaken = errors.New("somebody else has taken over this browser")
	// ErrBrowserNotYours: input without a takeover.
	ErrBrowserNotYours = errors.New("take the browser over first")
	// ErrBrowserGone: there is no page to act on.
	ErrBrowserGone = errors.New("this agent has no browser open")
)

// Watcher is the person in front of the live browser.
type Watcher struct {
	ID   uuid.UUID
	Name string
	// MayAct: the person may (still) hold the browser. Without it a look does
	// not renew what they hold.
	MayAct bool
}

// BrowserView is what a person watching sees.
type BrowserView struct {
	daemon.BrowserReply
	// State adds "asleep" to the daemon's: no sandbox is up.
	Mode string
	By   *Watcher
	// Opening: somebody has asked for the browser and its sandbox is starting.
	Opening bool
}

// Window is what the page is watched in: the picture's width in device pixels,
// and the size of the window in CSS pixels. Without a size the page stays as it
// is.
type Window struct {
	Picture       int
	Width, Height int
	Scale         float64
}

// browserStay is why a sandbox without work is still there.
type browserStay struct {
	until time.Time // renewed by opening it and by every act
	seen  time.Time // the last look of somebody who may act
	open  bool      // that look found a page
	// opening: asked for while no sandbox was up.
	opening bool
	// hand: until then the page is kept for a person the agent waits for.
	hand time.Time
}

// browserFit is the window that decides the size of the page.
type browserFit struct {
	who  uuid.UUID
	size Window
	seen time.Time
}

// BrowserAsleep: the agent has no sandbox, and so no browser.
const BrowserAsleep = "asleep"

// browserTap is a daemon link that keeps the answers of the live browser out
// of the agent's message loop. They belong to whoever asked, not to the task
// in progress — and a parked warm sandbox has no loop that would read them.
type browserTap struct {
	DaemonLink

	mu      sync.Mutex
	waiting map[string]chan daemon.BrowserReply
	// kept answers what the daemon asks and tells about sessions (#980), also
	// while the sandbox is parked and no task reads its messages.
	kept   func(ctx context.Context, link DaemonLink, msg daemon.Message)
	silent time.Time
	knows  bool // it has answered before
	done   chan struct{}
	ended  sync.Once
}

func newBrowserTap(l DaemonLink) *browserTap {
	return &browserTap{DaemonLink: l, waiting: map[string]chan daemon.BrowserReply{}, done: make(chan struct{})}
}

func (t *browserTap) end() { t.ended.Do(func() { close(t.done) }) }

func (t *browserTap) Close() error {
	t.end()
	return t.DaemonLink.Close()
}

func (t *browserTap) Receive(ctx context.Context) (daemon.Message, error) {
	for {
		msg, err := t.DaemonLink.Receive(ctx)
		if err != nil {
			// Over WebSocket a cancelled read closes the connection too.
			t.end()
			return msg, err
		}
		if t.kept != nil && (msg.Type == daemon.TypeRequestSessions || msg.Type == daemon.TypeKeepSessions) {
			t.kept(context.WithoutCancel(ctx), t.DaemonLink, msg)
			continue
		}
		if msg.Type != daemon.TypeBrowserReply {
			return msg, nil
		}
		if rep, err := daemon.DecodePayload[daemon.BrowserReply](msg); err == nil {
			t.mu.Lock()
			ch := t.waiting[rep.RequestID]
			delete(t.waiting, rep.RequestID)
			t.silent, t.knows = time.Time{}, true
			t.mu.Unlock()
			if ch != nil {
				ch <- rep // buffered, and handed out once
			}
		}
	}
}

func (t *browserTap) ask(ctx context.Context, req daemon.RequestBrowser) (daemon.BrowserReply, error) {
	req.RequestID = uuid.NewString()
	ch := make(chan daemon.BrowserReply, 1)
	t.mu.Lock()
	if time.Now().Before(t.silent) {
		t.mu.Unlock()
		return daemon.BrowserReply{State: daemon.BrowserUnsupported}, nil
	}
	t.waiting[req.RequestID] = ch
	t.mu.Unlock()
	defer func() {
		t.mu.Lock()
		delete(t.waiting, req.RequestID)
		t.mu.Unlock()
	}()
	msg, err := daemon.Encode(daemon.TypeRequestBrowser, req)
	if err != nil {
		return daemon.BrowserReply{}, err
	}
	// A context of its own: over WebSocket a write cut off by a person who
	// closed the page would take the agent's connection with it.
	sendCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
	defer cancel()
	if err := t.Send(sendCtx, msg); err != nil {
		return daemon.BrowserReply{}, err
	}
	timer := time.NewTimer(browserWait)
	defer timer.Stop()
	select {
	case rep := <-ch:
		return rep, nil
	case <-t.done:
		return daemon.BrowserReply{}, ErrBrowserGone
	case <-ctx.Done():
		return daemon.BrowserReply{}, ctx.Err()
	case <-timer.C:
		// A daemon of an older build ignores the question; one that has
		// answered before is only slow.
		t.mu.Lock()
		defer t.mu.Unlock()
		if t.knows {
			return daemon.BrowserReply{State: daemon.BrowserBusy, Error: "no answer in time"}, nil
		}
		t.silent = time.Now().Add(silentFor)
		return daemon.BrowserReply{State: daemon.BrowserUnsupported}, nil
	}
}

// browserHeld is a person holding one agent's browser.
type browserHeld struct {
	mode    string
	by      Watcher
	agent   agents.Agent
	tap     *browserTap
	since   time.Time
	lease   time.Time
	acts    int
	typed   bool
	visited []string
	over    chan struct{}
}

func (h *browserHeld) renew() {
	d := pausedLease
	if h.mode == BrowserTaken {
		d = takenLease
	}
	h.lease = time.Now().Add(d)
}

// browserDesk is what the orchestrator knows about live browsers.
type browserDesk struct {
	mu     sync.Mutex
	taps   map[uuid.UUID]*browserTap
	held   map[uuid.UUID]*browserHeld
	frames map[uuid.UUID]*sharedFrame
	// turns: holding, acting, renewing and giving back go one after the other
	// per agent, so that a late renewal cannot arrive behind the release.
	turns map[uuid.UUID]*sync.Mutex
	// keeping: a picture is being kept for this agent; true = and another after it.
	keeping map[uuid.UUID]bool
	stays   map[uuid.UUID]*browserStay
	fits    map[uuid.UUID]*browserFit
}

type sharedFrame struct {
	mu    sync.Mutex
	at    time.Time
	width int
	fit   Window
	tap   *browserTap
	reply daemon.BrowserReply
}

func newBrowserDesk() *browserDesk {
	return &browserDesk{taps: map[uuid.UUID]*browserTap{}, held: map[uuid.UUID]*browserHeld{},
		frames: map[uuid.UUID]*sharedFrame{}, turns: map[uuid.UUID]*sync.Mutex{},
		keeping: map[uuid.UUID]bool{}, stays: map[uuid.UUID]*browserStay{}, fits: map[uuid.UUID]*browserFit{}}
}

// stay returns the agent's entry. d.mu is held.
func (d *browserDesk) stay(agentID uuid.UUID) *browserStay {
	s := d.stays[agentID]
	if s == nil {
		s = &browserStay{}
		d.stays[agentID] = s
	}
	return s
}

// used: somebody has just done something in the browser.
func (d *browserDesk) used(agentID uuid.UUID) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.stay(agentID).until = time.Now().Add(usedFor)
}

// opening: the sandbox is to come up for a person, without any work.
func (d *browserDesk) opening(agentID uuid.UUID) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	s := d.stays[agentID]
	return s != nil && s.opening && time.Now().Before(s.until)
}

// linger decides, once the work is done, whether the sandbox stays for whoever
// is at its browser.
func (d *browserDesk) linger(agentID uuid.UUID) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	s := d.stays[agentID]
	if s == nil {
		return false
	}
	now := time.Now()
	switch {
	case now.Before(s.hand): // a task waits for somebody at this very page
	case now.Before(s.until) && (s.opening || now.Sub(s.seen) < unseenFor): // opened, or used
	case s.open && now.Sub(s.seen) < unseenFor/3:
		if until := now.Add(lingerFor); s.until.Before(until) {
			s.until = until
		}
	default:
		return false
	}
	return true
}

// left: nobody is at the browser of this parked sandbox any more.
func (d *browserDesk) left(agentID uuid.UUID) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	s, now := d.stays[agentID], time.Now()
	if s != nil && now.Before(s.hand) {
		return false
	}
	return s == nil || now.After(s.until) || (!s.opening && now.Sub(s.seen) > unseenFor)
}

// fitted returns the size the page is asked to take: that of one window, until
// it is gone. Two windows of different sizes would otherwise pull the page to
// and fro. Whoever has taken over goes first. d.mu is held.
func (d *browserDesk) fitted(agentID uuid.UUID, who Watcher, w Window) Window {
	size := Window{Width: w.Width, Height: w.Height, Scale: w.Scale}
	f, h := d.fits[agentID], d.held[agentID]
	taken := h != nil && h.mode == BrowserTaken
	if who.MayAct && w.Width > 0 && w.Height > 0 && (!taken || h.by.ID == who.ID) {
		if f == nil || (f.who == who.ID && f.size == size) || time.Since(f.seen) > fitHeld || (taken && f.who != who.ID) {
			f = &browserFit{who: who.ID, size: size, seen: time.Now()}
			d.fits[agentID] = f
		}
	}
	if f == nil || time.Since(f.seen) > fitHeld {
		return Window{}
	}
	return f.size
}

// turn waits for the agent's turn and returns its end.
func (d *browserDesk) turn(agentID uuid.UUID) func() {
	d.mu.Lock()
	m := d.turns[agentID]
	if m == nil {
		m = &sync.Mutex{}
		d.turns[agentID] = m
	}
	d.mu.Unlock()
	m.Lock()
	return m.Unlock
}

// attach makes a fresh daemon link the one that is asked.
func (d *browserDesk) attach(agentID uuid.UUID, t *browserTap) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.taps[agentID] = t
}

func (d *browserDesk) tap(agentID uuid.UUID) *browserTap {
	d.mu.Lock()
	defer d.mu.Unlock()
	t := d.taps[agentID]
	if t == nil {
		return nil
	}
	select {
	case <-t.done:
		delete(d.taps, agentID)
		delete(d.frames, agentID)
		return nil
	default:
		return t
	}
}

// WatchBrowser is one look at the page an agent has open.
func (o *Orchestrator) WatchBrowser(ctx context.Context, agentID uuid.UUID, who Watcher, win Window) (BrowserView, error) {
	width := win.Picture
	d := o.browsers
	view := BrowserView{Mode: BrowserAgent}
	t := d.tap(agentID)
	d.mu.Lock()
	if h := d.held[agentID]; h != nil {
		if h.by.ID == who.ID && who.MayAct {
			h.renew()
		}
		by := h.by
		view.Mode, view.By = h.mode, &by
	}
	f := d.frames[agentID]
	if f == nil && t != nil {
		f = &sharedFrame{}
		d.frames[agentID] = f
	}
	fit := d.fitted(agentID, who, win)
	if s := d.stays[agentID]; s != nil {
		view.Opening = s.opening && t == nil && time.Now().Before(s.until)
	}
	d.mu.Unlock()
	if t == nil {
		view.State = BrowserAsleep
		return view, nil
	}
	if width <= 0 || width > maxFrameSide {
		width = maxFrameSide
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.tap != t || f.width != width || f.fit != fit || time.Since(f.at) > frameShared {
		rep, err := t.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpFrame, MaxWidth: width,
			FitWidth: fit.Width, FitHeight: fit.Height, FitScale: fit.Scale})
		if errors.Is(err, ErrBrowserGone) {
			view.State = BrowserAsleep
			return view, nil
		}
		if err != nil {
			return view, err
		}
		f.reply, f.at, f.width, f.fit, f.tap = rep, time.Now(), width, fit, t
	}
	view.BrowserReply = f.reply
	if who.MayAct {
		d.mu.Lock()
		s := d.stay(agentID)
		s.seen, s.open = time.Now(), f.reply.State == daemon.BrowserOpen || f.reply.State == daemon.BrowserBusy
		if s.opening {
			s.opening = false // it is there
		}
		d.mu.Unlock()
	}
	return view, nil
}

// ControlBrowser gives an agent's browser to a person, holds it still, or
// gives it back to the agent. All three stand in the recording.
func (o *Orchestrator) ControlBrowser(ctx context.Context, agent agents.Agent, who Watcher, mode string) error {
	d := o.browsers
	defer d.turn(agent.ID)()
	if mode == BrowserAgent {
		d.mu.Lock()
		h := d.held[agent.ID]
		if h != nil && h.mode == BrowserTaken && h.by.ID != who.ID {
			d.mu.Unlock()
			return ErrBrowserTaken
		}
		d.mu.Unlock()
		if h != nil {
			o.freeBrowser(h, who.Name, "")
		}
		return nil
	}
	t := d.tap(agent.ID)
	if t == nil {
		return ErrBrowserGone
	}
	// The agent stands still before anybody is told it does.
	rep, err := t.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpHold, HoldSecs: holdSecs})
	if err != nil {
		return err
	}
	if rep.State != daemon.BrowserOpen {
		return ErrBrowserGone
	}
	d.mu.Lock()
	old := d.held[agent.ID]
	if old != nil && old.mode == BrowserTaken && old.by.ID != who.ID {
		d.mu.Unlock()
		return ErrBrowserTaken
	}
	if old != nil && old.mode == mode && old.by.ID == who.ID && old.tap == t {
		old.renew()
		d.mu.Unlock()
		return nil
	}
	h := &browserHeld{mode: mode, by: who, agent: agent, tap: t, since: time.Now(), over: make(chan struct{})}
	h.renew()
	d.held[agent.ID] = h
	d.stay(agent.ID).until = time.Now().Add(usedFor)
	d.mu.Unlock()
	if old != nil {
		// Paused, then taken over (or the other way round): the first ends
		// here, without letting the agent go in between.
		close(old.over)
		o.recordBrowser(old, "changed", who.Name)
	}
	o.recordBrowser(h, mode, who.Name)
	o.nebenlaeufig(func() { o.keepBrowser(h) })
	return nil
}

// OpenBrowser brings the agent's sandbox up for a person who wants to use its
// browser (#954): no task, no model, only the place. It stays while they are at
// it, and a task that arrives meanwhile is worked on in the same sandbox.
func (o *Orchestrator) OpenBrowser(agentID uuid.UUID) {
	d := o.browsers
	if d.tap(agentID) != nil {
		d.used(agentID)
		return
	}
	d.mu.Lock()
	s := d.stay(agentID)
	s.opening, s.until, s.seen = true, time.Now().Add(openFor), time.Now()
	d.mu.Unlock()
	o.WakeNow(agentID)
}

// openFailed: the sandbox asked for did not come up.
func (d *browserDesk) openFailed(agentID uuid.UUID) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if s := d.stays[agentID]; s != nil {
		s.opening = false
	}
}

// ActInBrowser carries out one act of the person who has taken over.
func (o *Orchestrator) ActInBrowser(ctx context.Context, agentID uuid.UUID, who Watcher, event map[string]any) error {
	d := o.browsers
	defer d.turn(agentID)()
	d.mu.Lock()
	h := d.held[agentID]
	if h == nil || h.mode != BrowserTaken || h.by.ID != who.ID {
		d.mu.Unlock()
		return ErrBrowserNotYours
	}
	h.renew()
	d.stay(agentID).until = time.Now().Add(usedFor)
	if event["type"] != "move" {
		h.acts++
	}
	switch event["type"] {
	case "text", "key":
		h.typed = true
	case "navigate":
		// Where to, without the query: it may carry what somebody typed.
		if raw, _ := event["url"].(string); raw != "" && len(h.visited) < 20 {
			if u, err := url.Parse(raw); err == nil {
				h.visited = append(h.visited, (&url.URL{Scheme: u.Scheme, Host: u.Host, Path: u.Path}).String())
			}
		}
	}
	d.mu.Unlock()
	rep, err := h.tap.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpInput, Input: event})
	if err != nil {
		return err
	}
	if rep.State == daemon.BrowserUnsupported {
		return ErrBrowserGone
	}
	if rep.Error != "" {
		return errors.New(rep.Error)
	}
	d.mu.Lock()
	delete(d.frames, agentID) // the next look is at what came of it
	d.mu.Unlock()
	return nil
}

// keepBrowser renews the daemon's hold while the lease runs, and ends it when
// the person has gone or the sandbox has.
func (o *Orchestrator) keepBrowser(h *browserHeld) {
	o.mu.Lock()
	base := o.base()
	o.mu.Unlock()
	tick := time.NewTicker(holdRenews)
	defer tick.Stop()
	for {
		select {
		case <-h.over:
			return
		case <-base.Done():
			return
		case <-h.tap.done:
			done := o.browsers.turn(h.agent.ID)
			o.freeBrowser(h, "", "sandbox ended")
			done()
			return
		case <-tick.C:
		}
		if !o.renewBrowser(base, h) {
			return
		}
	}
}

// renewBrowser keeps the hold for another round, or ends it once the person
// has not been seen for the length of the lease.
func (o *Orchestrator) renewBrowser(base context.Context, h *browserHeld) bool {
	d := o.browsers
	defer d.turn(h.agent.ID)()
	d.mu.Lock()
	current, gone := d.held[h.agent.ID] == h, time.Now().After(h.lease)
	d.mu.Unlock()
	if !current {
		return false
	}
	if gone {
		o.freeBrowser(h, "", "nobody there any more")
		return false
	}
	ctx, cancel := context.WithTimeout(base, browserWait)
	defer cancel()
	_, _ = h.tap.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpHold, HoldSecs: holdSecs})
	return true
}

// freeBrowser gives the browser back to the agent, once. The caller holds the
// agent's turn.
func (o *Orchestrator) freeBrowser(h *browserHeld, by, why string) {
	d := o.browsers
	d.mu.Lock()
	if d.held[h.agent.ID] != h {
		d.mu.Unlock()
		return
	}
	delete(d.held, h.agent.ID)
	close(h.over)
	d.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), browserWait)
	defer cancel()
	select {
	case <-h.tap.done:
	default:
		if rep, err := h.tap.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpFree}); err == nil {
			o.storeSessions(ctx, h.agent, daemon.KeepSessions{Sessions: rep.Sessions}, "")
		}
	}
	if why == "" {
		why = "given back"
	}
	o.recordBrowser(h, why, by)
}

// recordBrowser puts a person's hand on the browser into the recording: who,
// from when to when, how much, and which addresses they opened — not what they
// typed. h is no longer changed by anybody when its end is recorded.
func (o *Orchestrator) recordBrowser(h *browserHeld, what, by string) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	p := map[string]any{"browser": h.mode, "person": h.by.Name, "person_id": h.by.ID.String()}
	if what == h.mode {
		p["status"] = "browser_" + h.mode
	} else {
		p["status"], p["reason"] = "browser_returned", what
		p["seconds"] = int(time.Since(h.since).Seconds())
		if by != "" && by != h.by.Name {
			p["by"] = by
		}
		if h.mode == BrowserTaken {
			p["acts"], p["typed"] = h.acts, h.typed
			if len(h.visited) > 0 {
				p["opened"] = h.visited
			}
		}
	}
	var taskID *uuid.UUID
	var id uuid.UUID
	if o.Pool.QueryRow(ctx, "SELECT id FROM backlog_tasks WHERE agent_id=$1 AND state='in_progress' LIMIT 1",
		h.agent.ID).Scan(&id) == nil {
		taskID = &id
	}
	if err := o.Obs.Record(ctx, h.agent.OrgID, h.agent.ID, taskID, observability.KindLifecycle, p); err != nil {
		o.Log.Error("browser control not recorded", "agent", h.agent.ID, "err", err)
	}
	o.events.Publish(Event{Type: "recording", AgentID: h.agent.ID.String(), OrgID: h.agent.OrgID,
		Data: map[string]any{"kind": observability.KindLifecycle}})
}

// The agent asks a person to its browser (#959): the task is parked under
// backlog.BrowserKey, the sandbox stays with the page, and the person who says
// that the step is done wakes the task.

// awaitHand notes, once the work is done, whether a task waits for somebody at
// the page, and so until when it is kept.
func (o *Orchestrator) awaitHand(ctx context.Context, agentID uuid.UUID) {
	var until time.Time
	w, err := o.Backlog.WaitingAtBrowser(ctx, agentID)
	switch {
	case err == nil:
		until = w.Since.Add(handFor)
	case !errors.Is(err, backlog.ErrNotFound):
		o.Log.Warn("tasks waiting at the browser not read", "agent", agentID, "err", err)
	}
	d := o.browsers
	d.mu.Lock()
	defer d.mu.Unlock()
	if s := d.stays[agentID]; s != nil || !until.IsZero() {
		d.stay(agentID).hand = until
	}
}

// browserShown: this agent's browser can be watched at all. At the minimal
// recording depth it cannot.
func (o *Orchestrator) browserShown(ctx context.Context, agentID uuid.UUID) bool {
	lvl, err := o.Obs.EffectiveRecordingLevel(ctx, agentID)
	return err == nil && lvl != observability.LevelMinimal
}

// BrowserDone gives the browser back and wakes the task that waited for the
// person. ErrNotFound: none did.
func (o *Orchestrator) BrowserDone(ctx context.Context, agent agents.Agent, who Watcher) error {
	w, err := o.Backlog.WaitingAtBrowser(ctx, agent.ID)
	if err != nil {
		return err
	}
	// First the browser: the agent's next look must not run into the hold.
	if err := o.ControlBrowser(ctx, agent, who, BrowserAgent); err != nil {
		return err
	}
	if _, err := o.Backlog.Answer(ctx, w.TaskID, who.Name, who.Name+" was at your browser and says the step you asked for is done. "+
		"Look at the page before you go on. If it is not open any more, open it again."); err != nil {
		return err
	}
	if err := o.Obs.Record(ctx, agent.OrgID, agent.ID, &w.TaskID, observability.KindLifecycle, map[string]any{
		"status": "browser_done", "person": who.Name, "person_id": who.ID.String()}); err != nil {
		o.Log.Error("browser handover not recorded", "agent", agent.ID, "err", err)
	}
	o.publishTask(w.TaskID, agent)
	return nil
}
