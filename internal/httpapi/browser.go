package httpapi

import (
	"encoding/json"
	"errors"
	"fmt"
	"hash/fnv"
	"net/http"
	"net/url"
	"strconv"
	"time"
	"unicode/utf8"

	"covey/internal/access"
	"covey/internal/backlog"
	"covey/internal/daemon"
	"covey/internal/observability"
	"covey/internal/orchestrator"
)

/* The live browser of an agent (#887).

   Watching follows the recording: it shows the same work, only earlier, so the
   route carries recordingRule, and an agent recorded at the minimal depth is
   not shown at all — nobody gets to see live what the organisation decided not
   to look at. Pausing, taking over and acting on the page need Work on top. */

func browserHandRule() accessRule { return accessRule{need: access.Work, recording: true} }

type browserPage struct {
	URL     string   `json:"url"`
	Title   string   `json:"title"`
	Width   float64  `json:"width"`
	Height  float64  `json:"height"`
	Back    bool     `json:"back"`
	Forward bool     `json:"forward"`
	X       *float64 `json:"x,omitempty"`
	Y       *float64 `json:"y,omitempty"`
	// Trail is the pointer's way in the last seconds. N counts up, so that the
	// view shows each step once.
	Trail []browserMove `json:"trail,omitempty"`
}

type browserMove struct {
	N     int64   `json:"n"`
	X     float64 `json:"x"`
	Y     float64 `json:"y"`
	Click bool    `json:"click,omitempty"`
}

type browserAnswer struct {
	// State: open | none | busy | asleep | unsupported | withheld | unequipped.
	// With none, asleep, unsupported and unequipped the page and the picture
	// are the last ones the agent had, taken at At; without them there was none.
	State string       `json:"state"`
	Page  *browserPage `json:"page,omitempty"`
	// Image is a JPEG (base64), left out when it is the one the caller named
	// with ?have=.
	Image []byte            `json:"image,omitempty"`
	Rev   string            `json:"rev,omitempty"`
	Steps []daemon.LiveStep `json:"steps"`
	At    *time.Time        `json:"at,omitempty"`
	// Enabled goes with unequipped: the organisation has the browser switched
	// on, only this agent has no access to it.
	Enabled bool `json:"enabled,omitempty"`
	// Mode: agent | paused | taken, By who holds it, Mine whether that is the
	// caller. MayAct: the caller may pause and take over.
	Mode   string `json:"mode"`
	By     string `json:"by,omitempty"`
	Mine   bool   `json:"mine"`
	MayAct bool   `json:"may_act"`
	// Opening: the browser was asked for, its sandbox is starting.
	Opening bool `json:"opening,omitempty"`
	// MayKeep: the caller may let the agent stay signed in on the open page
	// when giving the browser back (#980).
	MayKeep bool `json:"may_keep,omitempty"`
	// Asks is what the agent waits for a person at its browser for (#959).
	Asks string `json:"asks,omitempty"`
}

func watcher(r *http.Request) orchestrator.Watcher {
	p := principalFrom(r)
	acc, m := accessFrom(r)
	return orchestrator.Watcher{ID: p.ID, Name: p.DisplayName,
		MayAct: browserHandRule().allows(acc, m, p, agentFrom(r))}
}

func (s *Server) browserWithheld(r *http.Request) (bool, error) {
	lvl, err := s.Obs.EffectiveRecordingLevel(r.Context(), agentFrom(r).ID)
	return lvl == observability.LevelMinimal, err
}

func (s *Server) handleBrowser(w http.ResponseWriter, r *http.Request) {
	agent := agentFrom(r)
	who := watcher(r)
	out := browserAnswer{Steps: []daemon.LiveStep{}, Mode: orchestrator.BrowserAgent, MayAct: who.MayAct}
	withheld, err := s.browserWithheld(r)
	if err != nil {
		mapErr(w, err)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	if withheld {
		out.State, out.MayAct = "withheld", false
		writeJSON(w, http.StatusOK, out)
		return
	}
	v, err := s.Orch.WatchBrowser(r.Context(), agent.ID, who, browserWindow(r))
	if err != nil {
		if r.Context().Err() != nil {
			return // nobody is looking any more
		}
		writeErr(w, http.StatusBadGateway, "the agent's browser does not answer: "+err.Error())
		return
	}
	out.State, out.Mode, out.Opening = v.State, v.Mode, v.Opening
	if v.State == daemon.BrowserOpen && v.By != nil && v.By.ID == who.ID {
		acc, m := accessFrom(r)
		out.MayKeep = loginRule().allows(acc, m, principalFrom(r), agent) && s.Orch.MayStaySignedIn(r.Context(), agent)
	}
	switch at, err := s.Backlog.WaitingAtBrowser(r.Context(), agent.ID); {
	case err == nil:
		out.Asks = at.Question
	case !errors.Is(err, backlog.ErrNotFound):
		mapErr(w, err)
		return
	}
	if v.By != nil {
		out.By, out.Mine = v.By.Name, v.By.ID == who.ID
	}
	if v.Steps != nil {
		out.Steps = v.Steps
	}
	switch v.State {
	case daemon.BrowserOpen:
		out.show(r, v.Page, v.Image)
	case daemon.BrowserBusy: // the caller keeps what it shows
	default:
		if err := s.browserLast(r, &out); err != nil {
			mapErr(w, err)
			return
		}
	}
	writeJSON(w, http.StatusOK, out)
}

// browserWindow reads what the page is watched in: ?width= is the picture's
// width in device pixels, ?w= and ?h= the window's size in CSS pixels.
//
// The page is not drawn narrower than minPageWidth. Below that most sites turn
// into their phone version, and the agent, which works on the same page, looks
// for a menu that is no longer there.
func browserWindow(r *http.Request) orchestrator.Window {
	q := r.URL.Query()
	n := func(k string) int { v, _ := strconv.Atoi(q.Get(k)); return v }
	w := orchestrator.Window{Picture: n("width")}
	wide, high := n("w"), n("h")
	if wide < 200 || high < 150 || wide > 8000 || high > 8000 {
		return w
	}
	w.Width, w.Height = wide, high
	if wide < minPageWidth {
		w.Width, w.Height = minPageWidth, high*minPageWidth/wide
	}
	w.Width, w.Height, w.Scale = min(w.Width, 2560), min(w.Height, 2000), 1
	if w.Picture > w.Width {
		w.Scale = 2
	}
	return w
}

const minPageWidth = 720

func (a *browserAnswer) show(r *http.Request, page map[string]any, image []byte) {
	raw, _ := json.Marshal(page)
	var p browserPage
	if json.Unmarshal(raw, &p) == nil {
		a.Page = &p
	}
	h := fnv.New64a()
	_, _ = h.Write(image)
	a.Rev = strconv.FormatUint(h.Sum64(), 36)
	if r.URL.Query().Get("have") != a.Rev {
		a.Image = image
	}
}

// browserLast fills in the page the agent was on last (#929), and says so where
// it could not have been on any.
func (s *Server) browserLast(r *http.Request, out *browserAnswer) error {
	ctx, agent := r.Context(), agentFrom(r)
	last, err := s.Orch.LastPage(ctx, agent.ID)
	if err != nil {
		return err
	}
	if last != nil {
		out.show(r, last.Page, last.Image)
		out.Steps, out.At = last.Steps, &last.TakenAt
	}
	if _, err := s.Targets.Definition(ctx, agent.OrgID, "browser"); err != nil {
		return nil // this build has no browser to give
	}
	granted, err := s.Registry.HasAccess(ctx, agent.ID, "browser", "")
	if err != nil {
		return err
	}
	_, off := s.Targets.System(ctx, agent.OrgID, "browser")
	if !granted || off != nil {
		out.State, out.Enabled = "unequipped", off == nil
	}
	return nil
}

func (s *Server) handleBrowserControl(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Mode string `json:"mode"`
		// Done, with the mode agent: the step the agent asked for is done, and
		// its task goes on (#959).
		Done bool `json:"done"`
		// Keep, with the mode agent: the person signed in on the open page and
		// lets the agent stay (#980).
		Keep bool `json:"keep"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<10)).Decode(&in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid body")
		return
	}
	switch in.Mode {
	case orchestrator.BrowserAgent:
	case orchestrator.BrowserPaused, orchestrator.BrowserTaken:
		if !s.browserShown(w, r) {
			return
		}
	default:
		writeErr(w, http.StatusBadRequest, "mode must be agent, paused or taken")
		return
	}
	out := map[string]string{"mode": in.Mode}
	if in.Keep && in.Mode == orchestrator.BrowserAgent {
		acc, m := accessFrom(r)
		if !loginRule().allows(acc, m, principalFrom(r), agentFrom(r)) {
			writeErr(w, http.StatusForbidden, "whoever may store this agent's logins may keep it signed in")
			return
		}
		site, err := s.Orch.KeepSession(r.Context(), agentFrom(r), watcher(r))
		// The browser goes back all the same; the person is told.
		if out["kept"] = site; err != nil {
			out["kept"], out["not_kept"] = "", err.Error()
		}
	}
	if in.Done && in.Mode == orchestrator.BrowserAgent {
		err := s.Orch.BrowserDone(r.Context(), agentFrom(r), watcher(r))
		if err == nil {
			writeJSON(w, http.StatusOK, out)
			return
		}
		// Answered in the chat meanwhile: then it is only given back.
		if !errors.Is(err, backlog.ErrNotFound) && !errors.Is(err, backlog.ErrInvalidTransition) {
			browserErr(w, err)
			return
		}
	}
	if err := s.Orch.ControlBrowser(r.Context(), agentFrom(r), watcher(r), in.Mode); err != nil {
		browserErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

// handleBrowserOpen brings the browser up for a person while the agent sleeps
// (#954).
func (s *Server) handleBrowserOpen(w http.ResponseWriter, r *http.Request) {
	if !s.browserShown(w, r) {
		return
	}
	agent := agentFrom(r)
	if agent.Killed || agent.Draft() {
		writeErr(w, http.StatusConflict, "this agent is stopped or not hired yet; it has no browser to open")
		return
	}
	granted, err := s.Registry.HasAccess(r.Context(), agent.ID, "browser", "")
	if err != nil {
		mapErr(w, err)
		return
	}
	if _, off := s.Targets.System(r.Context(), agent.OrgID, "browser"); !granted || off != nil {
		writeErr(w, http.StatusConflict, "this agent has no browser")
		return
	}
	s.Orch.OpenBrowser(agent.ID)
	writeJSON(w, http.StatusAccepted, map[string]bool{"opening": true})
}

func (s *Server) handleBrowserInput(w http.ResponseWriter, r *http.Request) {
	if !s.browserShown(w, r) {
		return
	}
	var in map[string]any
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 64<<10)).Decode(&in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid body")
		return
	}
	event, err := browserEvent(in)
	if err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Orch.ActInBrowser(r.Context(), agentFrom(r).ID, watcher(r), event); err != nil {
		browserErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// browserShown refuses to put a hand on a browser that is not shown.
func (s *Server) browserShown(w http.ResponseWriter, r *http.Request) bool {
	withheld, err := s.browserWithheld(r)
	if err != nil {
		mapErr(w, err)
		return false
	}
	if withheld {
		writeErr(w, http.StatusForbidden, "this agent is recorded at the minimal depth; its browser is not shown")
	}
	return !withheld
}

// browserEvent keeps exactly the fields an input of this kind has, so nothing
// else reaches the sandbox.
func browserEvent(in map[string]any) (map[string]any, error) {
	fields := map[string][]string{
		"click": {"x", "y", "count"}, "move": {"x", "y"}, "drag": {"x", "y", "tx", "ty"}, "scroll": {"x", "y", "dx", "dy"}, "text": {"text"}, "key": {"key"},
		"navigate": {"url"}, "back": {}, "forward": {}, "reload": {},
	}
	typ, _ := in["type"].(string)
	want, ok := fields[typ]
	if !ok {
		return nil, fmt.Errorf("unknown input %q", typ)
	}
	out := map[string]any{"type": typ}
	for _, f := range want {
		switch f {
		case "x", "y", "dx", "dy", "tx", "ty", "count":
			n, _ := in[f].(float64)
			if n < -20000 || n > 20000 {
				return nil, fmt.Errorf("%s is out of range", f)
			}
			out[f] = n
		default:
			v, _ := in[f].(string)
			if v == "" || utf8.RuneCountInString(v) > 8000 {
				return nil, fmt.Errorf("%s is missing or too long", f)
			}
			out[f] = v
		}
	}
	if u, ok := out["url"].(string); ok {
		p, err := url.Parse(u)
		if err != nil || (p.Scheme != "http" && p.Scheme != "https") || p.Host == "" {
			return nil, errors.New("only http and https addresses")
		}
	}
	return out, nil
}

func browserErr(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, orchestrator.ErrBrowserTaken), errors.Is(err, orchestrator.ErrBrowserNotYours),
		errors.Is(err, orchestrator.ErrBrowserGone):
		writeErr(w, http.StatusConflict, err.Error())
	default:
		writeErr(w, http.StatusBadGateway, "the agent's browser did not take this: "+err.Error())
	}
}
