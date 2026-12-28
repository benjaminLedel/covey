package daemon

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"sync"
	"time"

	"github.com/google/uuid"
)

/* Staying signed in (#980). The control plane keeps, sealed, the cookies of the
   sites an agent is signed in to, and hands them to its browser when that
   starts. Here they pass through memory: the daemon remembers which sites are
   kept and a digest of what was sent last, and writes nothing down. */

// SessionBrowser is a browser plugin that can hand out and take back what
// keeps somebody signed in. Asserted like LiveBrowser. What it hands out is its
// own and is not looked into.
type SessionBrowser interface {
	// SessionsFrom names the source a browser asks when it starts.
	SessionsFrom(load func(ctx context.Context) (map[string][]byte, error))
	// SessionSite is the site of the open page, empty where there is none.
	SessionSite(ctx context.Context) (string, error)
	// Sessions is what the browser holds of these sites; nil without a browser.
	Sessions(ctx context.Context, sites []string) (map[string][]byte, error)
	// DropSession signs the open browser out of a site.
	DropSession(ctx context.Context, site string) error
}

// RequestSessions asks for what is kept, when a browser starts.
type RequestSessions struct {
	RequestID string `json:"request_id"`
}

// InjectSessions is the answer.
type InjectSessions struct {
	RequestID string   `json:"request_id"`
	Sessions  Sessions `json:"sessions,omitempty"`
}

// KeepSessions tells the control plane what has changed. Fresh are the sites
// the agent has just signed in to; the others are taken only where something is
// kept already, so that one signed out of meanwhile does not come back.
type KeepSessions struct {
	Sessions Sessions `json:"sessions"`
	Fresh    []string `json:"fresh,omitempty"`
}

// Sessions is what is kept by site; null means signed out.
type Sessions map[string]json.RawMessage

// Never print them: a stray %v must not reach a log.
func (s Sessions) String() string { return fmt.Sprintf("%d sessions", len(s)) }

// GoString is the same for %#v.
func (s Sessions) GoString() string { return s.String() }

type keptSessions struct {
	mu   sync.Mutex
	sent map[string][32]byte
	// follow: the agent has just signed in, and the site may still be on its
	// way to another. That one is looked at before the next action.
	follow bool
}

func sessionBrowser() (SessionBrowser, bool) {
	b, _ := LiveBrowserSource()
	s, ok := b.(SessionBrowser)
	return s, ok
}

// loadSessions answers a browser that starts.
func (c *Client) loadSessions(ctx context.Context) (map[string][]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	req := RequestSessions{RequestID: uuid.NewString()}
	msg, err := c.request(ctx, TypeRequestSessions, req.RequestID, req)
	if err != nil {
		return nil, err
	}
	in, err := DecodePayload[InjectSessions](msg)
	if err != nil {
		return nil, errors.New("the kept sessions are unreadable")
	}
	out := map[string][]byte{}
	c.kept.mu.Lock()
	defer c.kept.mu.Unlock()
	c.kept.sent = map[string][32]byte{}
	for site, state := range in.Sessions {
		out[site] = state
		c.kept.sent[site] = sha256.Sum256(state)
	}
	return out, nil
}

// changedSessions looks at the kept sites and the fresh ones and returns what
// the control plane does not have yet.
func (c *Client) changedSessions(ctx context.Context, fresh ...string) Sessions {
	b, ok := sessionBrowser()
	if !ok {
		return nil
	}
	sites := slices.Clone(fresh)
	c.kept.mu.Lock()
	for s := range c.kept.sent {
		if !slices.Contains(sites, s) {
			sites = append(sites, s)
		}
	}
	c.kept.mu.Unlock()
	if len(sites) == 0 {
		return nil
	}
	// Not under the lock: a browser that starts holds its own and asks
	// loadSessions, which wants this one.
	now, err := b.Sessions(ctx, sites)
	if err != nil {
		c.log.Warn("sessions not read from the browser", "err", err)
		return nil
	}
	if now == nil {
		return nil // no browser, so nothing is known about any of them
	}
	c.kept.mu.Lock()
	defer c.kept.mu.Unlock()
	out := Sessions{}
	for _, s := range sites {
		state, there := now[s]
		sum, had := c.kept.sent[s]
		switch {
		case !there && had:
			out[s] = nil
			delete(c.kept.sent, s)
		case there && had && sum == sha256.Sum256(state):
		case there && (had || slices.Contains(fresh, s)): // else signed out of meanwhile
			out[s] = state
			c.kept.note(s, state)
		}
	}
	return out
}

// note remembers what was sent. k.mu is held.
func (k *keptSessions) note(site string, state []byte) {
	if k.sent == nil {
		k.sent = map[string][32]byte{}
	}
	k.sent[site] = sha256.Sum256(state)
}

// saveSessions sends what has changed. fresh are sites just signed in to.
func (c *Client) saveSessions(ctx context.Context, fresh ...string) {
	ctx, cancel := context.WithTimeout(ctx, liveAnswer)
	defer cancel()
	if s := c.changedSessions(ctx, fresh...); len(s) > 0 {
		_ = c.send(TypeKeepSessions, KeepSessions{Sessions: s, Fresh: fresh})
	}
}

// signedIn keeps the session of a sign-in the site took: that of the site the
// form was on and that of the one it led to.
func (c *Client) signedIn(ctx context.Context, from string) {
	c.kept.mu.Lock()
	c.kept.follow = true
	c.kept.mu.Unlock()
	if from != "" {
		c.saveSessions(ctx, from)
	}
}

// followSignIn looks once more where a sign-in has led to.
func (c *Client) followSignIn(ctx context.Context) {
	c.kept.mu.Lock()
	follow := c.kept.follow
	c.kept.follow = false
	c.kept.mu.Unlock()
	b, ok := sessionBrowser()
	if !follow || !ok {
		return
	}
	if site, err := b.SessionSite(ctx); err == nil && site != "" {
		c.saveSessions(ctx, site)
	}
}

// keepOpenSite keeps the session of the open page for a person who signed in.
func (c *Client) keepOpenSite(ctx context.Context) (string, Sessions, error) {
	b, ok := sessionBrowser()
	if !ok {
		return "", nil, errors.New("this sandbox's browser cannot stay signed in")
	}
	site, err := b.SessionSite(ctx)
	if err != nil || site == "" {
		return "", nil, errors.New("no https page is open")
	}
	s, err := b.Sessions(ctx, []string{site})
	if err != nil {
		return "", nil, err
	}
	state, ok := s[site]
	if !ok {
		return site, nil, errors.New(site + " has left nothing that could be kept")
	}
	c.kept.mu.Lock()
	defer c.kept.mu.Unlock()
	c.kept.note(site, state)
	return site, Sessions{site: state}, nil
}

// dropSite signs the browser out of a site and stops keeping it.
func (c *Client) dropSite(ctx context.Context, site string) error {
	c.kept.mu.Lock()
	delete(c.kept.sent, site)
	c.kept.mu.Unlock()
	if b, ok := sessionBrowser(); ok {
		return b.DropSession(ctx, site)
	}
	return nil
}
