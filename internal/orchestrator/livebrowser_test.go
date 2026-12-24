package orchestrator

import (
	"context"
	"errors"
	"log/slog"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/agents"
	"covey/internal/daemon"
	"covey/internal/observability"
)

// chanLink is a daemon link over channels; answer plays the daemon.
type chanLink struct {
	in     chan daemon.Message
	answer func(daemon.RequestBrowser) *daemon.BrowserReply
}

func (l *chanLink) Send(_ context.Context, m daemon.Message) error {
	req, err := daemon.DecodePayload[daemon.RequestBrowser](m)
	if err != nil || m.Type != daemon.TypeRequestBrowser {
		return err
	}
	if rep := l.answer(req); rep != nil {
		rep.RequestID = req.RequestID
		msg, _ := daemon.Encode(daemon.TypeBrowserReply, rep)
		l.in <- msg
	}
	return nil
}

func (l *chanLink) Receive(ctx context.Context) (daemon.Message, error) {
	select {
	case m := <-l.in:
		return m, nil
	case <-ctx.Done():
		return daemon.Message{}, ctx.Err()
	}
}
func (l *chanLink) Close() error { return nil }

// TestBrowserTap: answers of the live browser go to whoever asked, everything
// else to the agent's loop; a daemon that does not know the question makes the
// browser "unsupported" and is left alone for a while; a closed link ends the
// question.
func TestBrowserTap(t *testing.T) {
	defer func(d time.Duration) { browserWait = d }(browserWait)
	browserWait = 100 * time.Millisecond
	asked, silent := 0, false
	l := &chanLink{in: make(chan daemon.Message, 8)}
	l.answer = func(daemon.RequestBrowser) *daemon.BrowserReply {
		asked++
		if silent {
			return nil
		}
		return &daemon.BrowserReply{State: daemon.BrowserOpen, Image: []byte("jpeg")}
	}
	tap := newBrowserTap(l)
	d := newBrowserDesk()
	id := uuid.New()
	d.attach(id, tap)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	got := make(chan daemon.Message, 8)
	go func() {
		for {
			m, err := tap.Receive(ctx)
			if err != nil {
				return
			}
			got <- m
		}
	}()
	rep, err := tap.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpFrame})
	if err != nil || string(rep.Image) != "jpeg" {
		t.Fatalf("rep=%v err=%v", rep, err)
	}
	hb, _ := daemon.Encode(daemon.TypeHeartbeat, map[string]string{})
	l.in <- hb
	if m := <-got; m.Type != daemon.TypeHeartbeat {
		t.Fatalf("the agent's loop got %s", m.Type)
	}

	// Slow is not unknown: this daemon has answered before.
	silent = true
	if rep, err := tap.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpFrame}); err != nil || rep.State != daemon.BrowserBusy {
		t.Fatalf("rep=%v err=%v", rep, err)
	}
	tap.mu.Lock()
	tap.knows, asked = false, 1
	tap.mu.Unlock()
	for range 3 {
		if rep, err := tap.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpFrame}); err != nil || rep.State != daemon.BrowserUnsupported {
			t.Fatalf("rep=%v err=%v", rep, err)
		}
	}
	if asked != 2 {
		t.Fatalf("a silent daemon was asked %d times, want 2", asked)
	}

	if d.tap(id) != tap {
		t.Fatal("the link is not known")
	}
	_ = tap.Close()
	if d.tap(id) != nil {
		t.Fatal("a closed link is still asked")
	}
}

// TestBrowserLease: a takeover ends by itself once the person is not seen any
// more, the daemon is told, and a look of somebody else does not keep it up.
func TestBrowserLease(t *testing.T) {
	defer func(l, r time.Duration) { takenLease, holdRenews = l, r }(takenLease, holdRenews)
	takenLease, holdRenews = 150*time.Millisecond, 20*time.Millisecond
	ops := make(chan string, 256)
	l := &chanLink{in: make(chan daemon.Message, 64)}
	l.answer = func(r daemon.RequestBrowser) *daemon.BrowserReply {
		ops <- r.Op
		return &daemon.BrowserReply{State: daemon.BrowserOpen}
	}
	tap := newBrowserTap(l)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() { _, _ = tap.Receive(ctx) }()

	pool, err := pgxpool.New(ctx, "postgres://nobody@127.0.0.1:1/none?connect_timeout=1")
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	o := New(Options{Pool: pool, Obs: observability.NewStore(pool), Log: slog.New(slog.DiscardHandler)})
	agent := agents.Agent{ID: uuid.New()}
	o.browsers.attach(agent.ID, tap)
	ada, bob := Watcher{ID: uuid.New(), Name: "Ada", MayAct: true}, Watcher{ID: uuid.New(), Name: "Bob", MayAct: true}
	if err := o.ControlBrowser(ctx, agent, ada, BrowserTaken); err != nil {
		t.Fatal(err)
	}
	if err := o.ControlBrowser(ctx, agent, bob, BrowserTaken); !errors.Is(err, ErrBrowserTaken) {
		t.Fatalf("a second takeover: %v", err)
	}
	mode := func(w Watcher) string {
		v, err := o.WatchBrowser(ctx, agent.ID, w, Window{Picture: 800})
		if err != nil {
			t.Fatal(err)
		}
		return v.Mode
	}
	// Watched by whoever holds it, it outlasts its lease.
	for end := time.Now().Add(2 * takenLease); time.Now().Before(end); time.Sleep(10 * time.Millisecond) {
		if mode(ada) != BrowserTaken {
			t.Fatal("ended while the person was there")
		}
	}
	// Somebody else watching, and the person without the right, do not count.
	ada.MayAct = false
	for end := time.Now().Add(5 * time.Second); mode(bob) == BrowserTaken || mode(ada) == BrowserTaken; time.Sleep(10 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("the takeover does not end by itself")
		}
	}
	// The release is the last word: no renewal behind it.
	freed := time.After(5 * time.Second)
	for op := ""; op != daemon.BrowserOpFree; {
		select {
		case op = <-ops:
		case <-freed:
			t.Fatal("the daemon was not told")
		}
	}
	time.Sleep(5 * holdRenews)
	for len(ops) > 0 {
		if op := <-ops; op == daemon.BrowserOpHold {
			t.Fatal("held again after the release")
		}
	}
	if err := o.ActInBrowser(ctx, agent.ID, ada, map[string]any{"type": "reload"}); !errors.Is(err, ErrBrowserNotYours) {
		t.Fatalf("acting after the end: %v", err)
	}
}

// TestBrowserStays (#954): the sandbox stays after the work for whoever is at
// its browser, and not for anybody else.
func TestBrowserStays(t *testing.T) {
	d, id, now := newBrowserDesk(), uuid.New(), time.Now()
	set := func(s browserStay) { d.stays[id] = &s }
	if d.linger(id) || !d.left(id) {
		t.Fatal("nobody has looked")
	}
	set(browserStay{seen: now.Add(-time.Minute), open: true})
	if d.linger(id) {
		t.Fatal("somebody who left a minute ago keeps it")
	}
	set(browserStay{seen: now})
	if d.linger(id) {
		t.Fatal("there is no page to look at")
	}
	set(browserStay{seen: now, open: true})
	if !d.linger(id) || d.left(id) || !d.stays[id].until.After(now) {
		t.Fatal("somebody is looking")
	}
	set(browserStay{seen: now, until: now.Add(time.Minute)})
	if !d.linger(id) {
		t.Fatal("opened, and no page yet")
	}
	d.stays[id].seen = now.Add(-time.Hour)
	if !d.left(id) {
		t.Fatal("nobody there any more")
	}
	set(browserStay{seen: now, until: now.Add(-time.Second), open: true})
	if !d.left(id) {
		t.Fatal("looking alone does not keep it for good")
	}
}

// TestBrowserFit (#954): one window decides the size, and the person who has
// taken over goes first.
func TestBrowserFit(t *testing.T) {
	d, id := newBrowserDesk(), uuid.New()
	ada, bo := Watcher{ID: uuid.New(), MayAct: true}, Watcher{ID: uuid.New(), MayAct: true}
	size := func(w Watcher, width int) int {
		return d.fitted(id, w, Window{Picture: 1000, Width: width, Height: 700, Scale: 1}).Width
	}
	if size(Watcher{ID: uuid.New()}, 900) != 0 {
		t.Fatal("somebody who may only watch changes the agent's page")
	}
	if size(ada, 800) != 800 || size(bo, 1200) != 800 {
		t.Fatal("two windows pull the page to and fro")
	}
	d.held[id] = &browserHeld{mode: BrowserTaken, by: bo}
	if size(bo, 1200) != 1200 || size(ada, 800) != 1200 {
		t.Fatal("the one who has taken over does not decide")
	}
	d.fits[id].seen = time.Now().Add(-time.Minute)
	if size(bo, 900) != 900 {
		t.Fatal("a resized window is not followed")
	}
}
