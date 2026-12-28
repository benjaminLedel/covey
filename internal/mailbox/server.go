package mailbox

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strings"

	"github.com/benjaminLedel/covey-plugin-sdk/target"
)

// ServerSecret is the organisation secret a mail server is kept under, as one
// sealed document. It never reaches an agent: nothing brokers it.
// #nosec G101 — the key the document is stored under, not the document.
const ServerSecret = "mail_server_admin"

// Kinds of mail server covey can create accounts on.
const (
	KindMailcow   = "mailcow"
	KindMicrosoft = "microsoft"
)

// Server is where an organisation's agents get their addresses from, with the
// key that may create accounts there.
type Server struct {
	Kind   string `json:"kind"`
	Domain string `json:"domain"`
	// Key is mailcow's API key, or the app registration that may create users
	// (tenant:client:secret).
	Key string `json:"key,omitempty"`
	// API is mailcow's web address, Host where IMAP and SMTP answer; empty is
	// the host of API.
	API  string `json:"api,omitempty"`
	Host string `json:"host,omitempty"`
	// Microsoft only: the app registration the agents work with, the licence
	// each gets, and the country it is used in.
	App     string `json:"app,omitempty"`
	Licence string `json:"licence,omitempty"`
	Country string `json:"country,omitempty"`
}

var (
	domainRe  = regexp.MustCompile(`^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]$`)
	hostRe    = regexp.MustCompile(`^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$`)
	guidRe    = regexp.MustCompile(`^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$`)
	countryRe = regexp.MustCompile(`^[A-Z]{2}$`)
)

// Clean checks what somebody entered. The secrets are named, never repeated.
func (s Server) Clean() (Server, error) {
	t := strings.TrimSpace
	s = Server{Kind: t(s.Kind), Domain: strings.ToLower(strings.TrimPrefix(t(s.Domain), "@")), Key: t(s.Key),
		API: strings.TrimRight(t(s.API), "/"), Host: t(s.Host), App: t(s.App), Licence: t(s.Licence), Country: strings.ToUpper(t(s.Country))}
	if !domainRe.MatchString(s.Domain) {
		return s, errors.New("the domain is the part after the @, for example example.org")
	}
	switch s.Kind {
	case KindMailcow:
		s.App, s.Licence, s.Country = "", "", ""
		if s.API != "" && !strings.Contains(s.API, "://") {
			s.API = "https://" + s.API
		}
		u, err := url.Parse(s.API)
		if err != nil || u.Scheme != "https" && !local(u) || u.Host == "" || u.User != nil || u.RawQuery != "" {
			return s, errors.New("the address of mailcow is an https address, for example https://mail.example.org")
		}
		s.API = u.Scheme + "://" + u.Host
		if s.Host != "" && !hostRe.MatchString(s.Host) && !strings.Contains(s.Host, "://") {
			return s, errors.New("the mail server is a host name")
		}
		if s.Key == "" {
			return s, errors.New("the API key is missing")
		}
	case KindMicrosoft:
		s.API, s.Host = "", ""
		switch {
		case strings.Count(s.Key, ":") < 2:
			return s, errors.New("the app registration that creates accounts is missing (tenant, client, secret)")
		case strings.Count(s.App, ":") < 2:
			return s, errors.New("the app registration the agents work with is missing (tenant, client, secret)")
		case s.App == s.Key:
			return s, errors.New("the agents need an app registration of their own: with this one they could create users")
		case !guidRe.MatchString(s.Licence):
			return s, errors.New("the licence is the skuId of a licence with a mailbox")
		case !countryRe.MatchString(s.Country):
			return s, errors.New("the country has two letters, for example DE")
		}
	default:
		return s, fmt.Errorf("the kind of server is %s or %s", KindMailcow, KindMicrosoft)
	}
	return s, nil
}

func local(u *url.URL) bool {
	return u != nil && u.Scheme == "http" && (u.Hostname() == "127.0.0.1" || u.Hostname() == "localhost")
}

// Merge fills the secrets a form left empty from what is stored, so that a
// change of the domain does not ask for the key again. Not across servers: a
// key must not travel to an address somebody else entered.
func (s Server) Merge(have Server) Server {
	next, _ := s.Clean()
	if s.Kind != have.Kind || (s.Kind == KindMailcow && next.API != have.API) {
		return s
	}
	if strings.TrimSpace(s.Key) == "" {
		s.Key = have.Key
	}
	if strings.TrimSpace(s.App) == "" {
		s.App = have.App
	}
	return s
}

// System is the target system its accounts are used with.
func (s Server) System() string {
	if s.Kind == KindMicrosoft {
		return "m365"
	}
	return "email"
}

// Admin is what the plugin gets to create and block accounts.
func (s Server) Admin() (target.Credential, map[string]string) {
	if s.Kind == KindMicrosoft {
		return target.Credential{Token: s.Key},
			map[string]string{"domain": s.Domain, "app": s.App, "licence": s.Licence, "country": s.Country}
	}
	host := s.Host
	if host == "" {
		if u, err := url.Parse(s.API); err == nil {
			host = u.Hostname()
		}
	}
	return target.Credential{BaseURL: host, Token: s.Key}, map[string]string{"domain": s.Domain, "api": s.API}
}

// Seal and ParseServer are the form it is stored in.
func (s Server) Seal() string { raw, _ := json.Marshal(s); return string(raw) }

func ParseServer(raw string) (Server, error) {
	var s Server
	if raw == "" {
		return s, ErrNoServer
	}
	if err := json.Unmarshal([]byte(raw), &s); err != nil {
		return s, errors.New("the stored mail server is unreadable")
	}
	return s, nil
}

// ErrNoServer: nobody connected a mail server.
var ErrNoServer = errors.New("no mail server is connected")
