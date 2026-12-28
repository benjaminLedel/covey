package secrets

import (
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"strings"
	"time"

	"golang.org/x/net/publicsuffix"
)

/* Sessions (#980): what keeps an agent signed in on a site between two runs.
   Stored like a login, under a key of its own, because it is worth as much
   while it lasts. */

const sessionPrefix = "session:"

// Session is what is kept of one site. A site is a registrable domain here,
// as far as a cookie reaches.
type Session struct {
	Since time.Time `json:"since"`
	// By is the person who signed in and let the agent stay; empty when covey
	// did it with a login of the agent.
	By string `json:"by,omitempty"`
	// State is the browser plugin's own and is passed on as it is.
	State json.RawMessage `json:"state"`
}

// IsSession says whether a key holds a session.
func IsSession(key string) bool { return strings.HasPrefix(key, sessionPrefix) }

// SessionKey is the key the session of a site is stored under.
func SessionKey(site string) string { return sessionPrefix + site }

// SessionSite is the site of a session's key.
func SessionSite(key string) string { return strings.TrimPrefix(key, sessionPrefix) }

// SiteOf is the site a session for this host is kept under: its registrable
// domain, or the host itself where it has none. The browser plugin names sites
// the same way.
func SiteOf(host string) string {
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	host = strings.Trim(strings.ToLower(host), ".[]")
	if _, err := netip.ParseAddr(host); err == nil {
		return host
	}
	if s, err := publicsuffix.EffectiveTLDPlusOne(host); err == nil {
		return s
	}
	return host
}

// IsSignIn says whether a key holds a login or a session: neither is listed
// with the other secrets, exported or put in place of a placeholder.
func IsSignIn(key string) bool { return IsLogin(key) || IsSession(key) }

// Seal is the stored form.
func (s Session) Seal() (string, error) {
	b, err := json.Marshal(s)
	return string(b), err
}

// OpenSession reads the stored form. The error never carries the value.
func OpenSession(v string) (Session, error) {
	var s Session
	if err := json.Unmarshal([]byte(v), &s); err != nil || len(s.State) == 0 {
		return Session{}, errors.New("the stored session is unreadable")
	}
	return s, nil
}
