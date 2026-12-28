package daemon

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"time"

	"github.com/benjaminLedel/covey-plugin-sdk/target"
)

// The live browser (#887): a person watches the page the agent has open,
// holds the agent's browser still, or acts on the page themselves.
//
// The control plane asks, the daemon answers — one request, one reply, no
// stream. Nobody watching means nobody asking, and then nothing is drawn.
// Whether the person may is decided in the control plane; the daemon carries
// out, as everywhere (spec/01).

// LiveBrowser is what a browser plugin offers beside its actions. Asserted on
// the installed plugin rather than demanded: one without it cannot be watched,
// and says so.
type LiveBrowser interface {
	// LiveFrame is a JPEG of the visible part of the open page and what
	// belongs to it (url, title, width, height, back, forward, x, y). ok is
	// false when no browser is open; looking must not start one.
	LiveFrame(ctx context.Context, maxWidth int) (jpeg []byte, meta map[string]any, ok bool, err error)
	// LiveInput is one act of a person on that page.
	LiveInput(ctx context.Context, event map[string]any) error
}

// fittedBrowser is a browser whose page can take the size of the window it is
// watched in (#954). One without it is shown as it is.
type fittedBrowser interface {
	LiveFit(ctx context.Context, width, height int, scale float64) error
}

// LiveBrowserSource finds the browser plugin of this sandbox. A seam for
// tests, like workplaceSource.
var LiveBrowserSource = func() (LiveBrowser, bool) {
	sys, ok := target.Get("browser")
	if !ok {
		return nil, false
	}
	b, ok := sys.(LiveBrowser)
	return b, ok
}

const (
	// liveAnswer bounds one request; the control plane waits a little longer.
	liveAnswer = 5 * time.Second
	// holdPatience is how long an action of the agent waits for the browser to
	// be free. After that it gets an answer instead: the call sits in a shell
	// that gives up after two minutes, and an agent that is told waits better
	// than one whose command was cut off.
	holdPatience = 80 * time.Second
	// maxLiveSteps bounds the list of steps on the page.
	maxLiveSteps = 24
)

// browserHold keeps the agent's browser actions back while a person has the
// browser. Always with an end: the control plane renews it while the person is
// there, and a control plane that is gone must not leave the agent standing.
type browserHold struct {
	mu      sync.Mutex
	until   time.Time
	changed chan struct{}
	steps   []LiveStep
}

func (h *browserHold) set(d time.Duration) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.until = time.Now().Add(d)
	if h.changed != nil {
		close(h.changed)
		h.changed = nil
	}
}

// wait returns once the browser is the agent's, or false when it was not
// within patience or ctx ended.
func (h *browserHold) wait(ctx context.Context, patience time.Duration) bool {
	end := time.Now().Add(patience)
	for {
		h.mu.Lock()
		left := time.Until(h.until)
		if left <= 0 {
			h.mu.Unlock()
			return ctx.Err() == nil
		}
		if h.changed == nil {
			h.changed = make(chan struct{})
		}
		ch := h.changed
		h.mu.Unlock()
		rest := time.Until(end)
		if rest <= 0 {
			return false
		}
		t := time.NewTimer(min(left, rest))
		select {
		case <-ch:
		case <-t.C:
		case <-ctx.Done():
			t.Stop()
			return false
		}
		t.Stop()
	}
}

// begin notes a step of the agent; the returned function notes its end. A
// navigation starts a new page and with it a new list. Only the action and
// where it lands — never what is typed.
func (h *browserHold) begin(action string, params json.RawMessage) func(ok bool) {
	var in struct {
		URL      string `json:"url"`
		Selector string `json:"selector"`
	}
	_ = json.Unmarshal(params, &in)
	at := in.Selector
	if action == "navigate" {
		at = in.URL
	}
	if r := []rune(at); len(r) > 120 {
		at = string(r[:120]) + "…"
	}
	s := LiveStep{Action: action, Target: at, State: "run", At: time.Now()}
	h.mu.Lock()
	defer h.mu.Unlock()
	if action == "navigate" {
		h.steps = nil
	}
	if len(h.steps) >= maxLiveSteps {
		h.steps = h.steps[1:]
	}
	h.steps = append(h.steps, s)
	return func(ok bool) {
		h.mu.Lock()
		defer h.mu.Unlock()
		for i := range h.steps {
			if h.steps[i].At.Equal(s.At) {
				h.steps[i].State = "failed"
				if ok {
					h.steps[i].State = "ok"
				}
			}
		}
	}
}

func (h *browserHold) recent() []LiveStep {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]LiveStep{}, h.steps...)
}

// liveBrowser answers one request of the control plane.
func (c *Client) liveBrowser(ctx context.Context, req RequestBrowser) {
	ctx, cancel := context.WithTimeout(ctx, liveAnswer)
	defer cancel()
	_ = c.send(TypeBrowserReply, c.answerBrowser(ctx, req))
}

func (c *Client) answerBrowser(ctx context.Context, req RequestBrowser) BrowserReply {
	out := BrowserReply{RequestID: req.RequestID, State: BrowserOpen}
	b, ok := LiveBrowserSource()
	if !ok {
		out.State = BrowserUnsupported
		return out
	}
	switch req.Op {
	case BrowserOpHold:
		c.browser.set(time.Duration(req.HoldSecs) * time.Second)
	case BrowserOpFree:
		// Before the agent goes on: what the person did may have renewed a
		// session or ended one.
		out.Sessions = c.changedSessions(ctx)
		c.browser.set(0)
	case BrowserOpKeep:
		var err error
		if out.Site, out.Sessions, err = c.keepOpenSite(ctx); err != nil {
			out.Error = err.Error()
		}
	case BrowserOpDrop:
		if err := c.dropSite(ctx, req.Site); err != nil {
			out.Error = err.Error()
		}
	case BrowserOpInput:
		if err := b.LiveInput(ctx, req.Input); err != nil {
			// The browser's own words, without the input: an error that
			// quotes what was typed would carry it to where it is kept.
			out.Error = err.Error()
			if t, _ := req.Input["text"].(string); t != "" && strings.Contains(out.Error, t) {
				out.Error = "the input was refused"
			}
		}
	case BrowserOpFrame:
		if f, ok := b.(fittedBrowser); ok && req.FitWidth > 0 && req.FitHeight > 0 {
			// A page that would not change its size is still worth a picture.
			_ = f.LiveFit(ctx, req.FitWidth, req.FitHeight, req.FitScale)
		}
		img, meta, open, err := b.LiveFrame(ctx, req.MaxWidth)
		switch {
		case err != nil:
			out.State, out.Error = BrowserBusy, err.Error()
		case !open:
			out.State = BrowserNone
			return out
		default:
			out.Image, out.Page = img, meta
		}
		out.Steps = c.browser.recent()
	default:
		out.Error = "unknown request " + req.Op
	}
	return out
}
