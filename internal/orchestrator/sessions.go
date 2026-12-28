package orchestrator

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/daemon"
	"covey/internal/guardrails"
	"covey/internal/observability"
	"covey/internal/secrets"
)

// Staying signed in (#980): what the daemon hands over of the sites an agent is
// signed in to is sealed like its logins, and handed back when its browser
// starts. What is recorded is the site and who, never what is kept.

const (
	maxSessions     = 50
	maxSessionBytes = 256 << 10
	sessionsWithin  = 10 * time.Second
)

// ErrStillSignedIn: the session is deleted, but not in the browser that is open.
var ErrStillSignedIn = errors.New("the session is deleted, but the open browser did not answer; the agent is signed out once it starts anew")

// MayStaySignedIn: signing in is open to this agent without a question. Where a
// guard rail denies browser:login or wants an approval for it, a kept session
// would be the way round.
func (o *Orchestrator) MayStaySignedIn(ctx context.Context, agent agents.Agent) bool {
	if !o.hasBrowser(ctx, agent) {
		return false
	}
	if ok, err := o.Targets.AgentToolAllowed(ctx, agent.ID, "browser", "login"); err != nil || !ok {
		return false
	}
	if _, ok := o.scopeAllows(ctx, agent, "browser", "login"); !ok {
		return false
	}
	rules, err := o.Rails.List(ctx, agent.OrgID)
	return err == nil && guardrails.Evaluate(rules, agent.ID, "browser:login").Decision == guardrails.Allow
}

// Sessions is where an agent is signed in, by site.
func (o *Orchestrator) Sessions(ctx context.Context, agent agents.Agent) (map[string]secrets.Session, error) {
	keys, err := o.Secrets.AgentPreviews(ctx, agent.OrgID, agent.ID)
	if err != nil {
		return nil, err
	}
	out := map[string]secrets.Session{}
	for _, k := range keys {
		if !secrets.IsSession(k.Key) {
			continue
		}
		// One that cannot be read is listed all the same, so that it can be
		// removed.
		var s secrets.Session
		if v, err := o.Secrets.Resolve(ctx, agent.OrgID, agent.ID, k.Key); err == nil {
			s, _ = secrets.OpenSession(v)
		}
		out[secrets.SessionSite(k.Key)] = s
	}
	return out, nil
}

// sessionMessage takes what a daemon asks or tells about sessions.
func (o *Orchestrator) sessionMessage(ctx context.Context, link DaemonLink, agentID uuid.UUID, msg daemon.Message) {
	ctx, cancel := context.WithTimeout(ctx, sessionsWithin)
	defer cancel()
	agent, err := o.Registry.Get(ctx, agentID)
	if err != nil {
		o.Log.Error("sessions: agent not read", "agent", agentID, "err", err)
		return
	}
	if msg.Type == daemon.TypeKeepSessions {
		if in, err := daemon.DecodePayload[daemon.KeepSessions](msg); err == nil {
			o.storeSessions(ctx, agent, in, "")
		}
		return
	}
	req, err := daemon.DecodePayload[daemon.RequestSessions](msg)
	if err != nil {
		return
	}
	out := daemon.InjectSessions{RequestID: req.RequestID, Sessions: daemon.Sessions{}}
	if o.MayStaySignedIn(ctx, agent) {
		kept, err := o.Sessions(ctx, agent)
		if err != nil {
			o.Log.Error("sessions not read", "agent", agentID, "err", err)
		}
		for site, s := range kept {
			if len(s.State) == 0 {
				continue
			}
			out.Sessions[site] = s.State
			o.recordSession(ctx, agent, observability.KindCredential, map[string]any{"system": secrets.SessionKey(site), "granted": true})
		}
	}
	if err := o.sendMsg(ctx, link, daemon.TypeInjectSessions, out); err != nil {
		o.Log.Warn("sessions not handed over", "agent", agentID, "err", err)
	}
}

// storeSessions takes over what a daemon found changed. by is the person who
// signed in, empty for covey's own sign-in.
func (o *Orchestrator) storeSessions(ctx context.Context, agent agents.Agent, in daemon.KeepSessions, by string) {
	if len(in.Sessions) == 0 {
		return
	}
	fail := func(site string, err error) {
		o.Log.Error("session not kept", "agent", agent.ID, "site", site, "err", err)
	}
	kept, err := o.Sessions(ctx, agent)
	if err != nil {
		fail("", err)
		return
	}
	fresh := map[string]bool{}
	for _, s := range in.Fresh {
		fresh[s] = true
	}
	may := o.MayStaySignedIn(ctx, agent)
	for site, state := range in.Sessions {
		key := secrets.SessionKey(site)
		old, had := kept[site]
		if len(state) == 0 || string(state) == "null" {
			if had {
				if err := o.Secrets.DeleteAgent(ctx, agent.OrgID, agent.ID, key); err != nil {
					fail(site, err)
				}
			}
			continue
		}
		if !may || !had && !fresh[site] || !had && len(kept) >= maxSessions || len(state) > maxSessionBytes || site == "" || len(site) > 253 {
			continue
		}
		s := secrets.Session{Since: old.Since, By: old.By, State: state}
		if fresh[site] {
			s.Since, s.By = time.Now().UTC(), by
		}
		v, err := s.Seal()
		if err == nil {
			err = o.Secrets.PutAgent(ctx, agent.OrgID, agent.ID, key, v)
		}
		if err == nil {
			err = o.Secrets.MarkAgentSensitive(ctx, agent.OrgID, agent.ID, key)
		}
		if err != nil {
			fail(site, err)
			continue
		}
		kept[site] = s
		if fresh[site] {
			o.recordSession(ctx, agent, observability.KindLifecycle, map[string]any{"status": "signed_in", "site": site, "person": by})
		}
	}
}

func (o *Orchestrator) recordSession(ctx context.Context, agent agents.Agent, kind string, p map[string]any) {
	if err := o.Obs.Record(ctx, agent.OrgID, agent.ID, nil, kind, p); err != nil {
		o.Log.Error("session not recorded", "agent", agent.ID, "err", err)
	}
}

// KeepSession lets the agent stay signed in on the page that who, holding the
// browser, has open. It returns the site.
func (o *Orchestrator) KeepSession(ctx context.Context, agent agents.Agent, who Watcher) (string, error) {
	d := o.browsers
	defer d.turn(agent.ID)()
	d.mu.Lock()
	h := d.held[agent.ID]
	d.mu.Unlock()
	if h == nil || h.by.ID != who.ID {
		return "", ErrBrowserNotYours
	}
	if !o.MayStaySignedIn(ctx, agent) {
		return "", errors.New("a guard rail or its access keeps this agent from staying signed in")
	}
	rep, err := h.tap.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpKeep})
	switch {
	case err != nil:
		return "", err
	case rep.Error != "":
		return "", errors.New(rep.Error)
	case rep.Site == "" || len(rep.Sessions) == 0:
		return "", errors.New("this sandbox's browser cannot stay signed in")
	}
	o.storeSessions(ctx, agent, daemon.KeepSessions{Sessions: rep.Sessions, Fresh: []string{rep.Site}}, who.Name)
	now, err := o.Sessions(ctx, agent)
	if err != nil {
		return "", err
	}
	if _, ok := now[rep.Site]; !ok {
		return "", errors.New("the session could not be kept")
	}
	return rep.Site, nil
}

// SignOut forgets the session of a site and takes it out of a browser that is
// open. The site itself is not told. ErrNotFound: none was kept; an open browser
// is signed out all the same.
func (o *Orchestrator) SignOut(ctx context.Context, agent agents.Agent, site, who string) error {
	kept, err := o.Sessions(ctx, agent)
	if err != nil {
		return err
	}
	var none error
	if _, ok := kept[site]; !ok {
		none = secrets.ErrNotFound
	} else {
		if err := o.Secrets.DeleteAgent(ctx, agent.OrgID, agent.ID, secrets.SessionKey(site)); err != nil {
			return err
		}
		o.recordSession(ctx, agent, observability.KindLifecycle, map[string]any{"status": "signed_out", "site": site, "person": who})
	}
	t := o.browsers.tap(agent.ID)
	if t == nil {
		return none
	}
	rep, err := t.ask(ctx, daemon.RequestBrowser{Op: daemon.BrowserOpDrop, Site: site})
	if errors.Is(err, ErrBrowserGone) {
		return none
	}
	if err == nil && rep.Error != "" {
		err = errors.New(rep.Error)
	}
	if err != nil {
		o.Log.Warn("open browser not signed out", "agent", agent.ID, "site", site, "err", err)
		return ErrStillSignedIn
	}
	return none
}
