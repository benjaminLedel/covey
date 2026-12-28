package mailbox

import (
	"context"
	"encoding/xml"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"covey/internal/netguard"
)

// Endpoint is one side of a mail server. Security is tls or starttls; a
// connection without encryption is not offered.
type Endpoint struct {
	Host     string `json:"host"`
	Port     int    `json:"port"`
	Security string `json:"security"`
}

// Found is where an address is served, as far as its domain says.
type Found struct {
	IMAP *Endpoint `json:"imap,omitempty"`
	SMTP *Endpoint `json:"smtp,omitempty"`
	User string    `json:"user,omitempty"`
	// Microsoft: the domain is hosted there, where a password does not open a
	// mailbox any more.
	Microsoft bool `json:"microsoft,omitempty"`
}

// Find asks the domain of an address where its mail is served: its own
// autoconfiguration, then the service records, then the usual names. No third
// party is asked. ctx carries the outbound guard.
func Find(ctx context.Context, address string) Found {
	ctx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	_, domain, _ := strings.Cut(address, "@")
	var f Found
	if mx, err := net.DefaultResolver.LookupMX(ctx, domain); err == nil {
		for _, m := range mx {
			if strings.HasSuffix(strings.ToLower(strings.TrimSuffix(m.Host, ".")), ".mail.protection.outlook.com") {
				f.Microsoft = true
				return f
			}
		}
	}
	q := "?emailaddress=" + url.QueryEscape(address)
	for _, u := range []string{"https://autoconfig." + domain + "/mail/config-v1.1.xml" + q, "https://" + domain + "/.well-known/autoconfig/mail/config-v1.1.xml" + q} {
		if raw, err := fetch(ctx, u); err == nil {
			if g, ok := parseAutoconfig(raw, address); ok {
				return g
			}
		}
	}
	f.IMAP = service(ctx, domain, map[string]string{"imaps": "tls", "imap": "starttls"}, "imaps", "imap")
	f.SMTP = service(ctx, domain, map[string]string{"submissions": "tls", "submission": "starttls"}, "submissions", "submission")
	if f.IMAP == nil {
		f.IMAP = usual(ctx, domain, "imap", Endpoint{Port: 993, Security: "tls"})
	}
	if f.SMTP == nil {
		f.SMTP = usual(ctx, domain, "smtp", Endpoint{Port: 587, Security: "starttls"}, Endpoint{Port: 465, Security: "tls"})
	}
	return f
}

func fetch(ctx context.Context, u string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	client := &http.Client{Transport: netguard.Transport(), CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if len(via) > 3 || r.URL.Scheme != "https" {
			return http.ErrUseLastResponse
		}
		return nil
	}}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, http.ErrMissingFile
	}
	return io.ReadAll(io.LimitReader(resp.Body, 256<<10))
}

type autoServer struct {
	Type     string   `xml:"type,attr"`
	Host     string   `xml:"hostname"`
	Port     int      `xml:"port"`
	Socket   string   `xml:"socketType"`
	User     string   `xml:"username"`
	Password []string `xml:"authentication"`
}

func parseAutoconfig(raw []byte, address string) (Found, bool) {
	var doc struct {
		In  []autoServer `xml:"emailProvider>incomingServer"`
		Out []autoServer `xml:"emailProvider>outgoingServer"`
	}
	if xml.Unmarshal(raw, &doc) != nil {
		return Found{}, false
	}
	local, domain, _ := strings.Cut(address, "@")
	fill := strings.NewReplacer("%EMAILADDRESS%", address, "%EMAILLOCALPART%", local, "%EMAILDOMAIN%", domain)
	var f Found
	pick := func(list []autoServer, kind string) *Endpoint {
		for _, s := range list {
			sec := map[string]string{"SSL": "tls", "STARTTLS": "starttls"}[s.Socket]
			host := fill.Replace(strings.TrimSpace(s.Host))
			if !strings.EqualFold(s.Type, kind) || sec == "" || !hostRe.MatchString(host) || s.Port < 1 || s.Port > 65535 {
				continue
			}
			if f.User == "" {
				f.User = fill.Replace(strings.TrimSpace(s.User))
			}
			return &Endpoint{Host: host, Port: s.Port, Security: sec}
		}
		return nil
	}
	f.IMAP, f.SMTP = pick(doc.In, "imap"), pick(doc.Out, "smtp")
	return f, f.IMAP != nil && f.SMTP != nil
}

func service(ctx context.Context, domain string, security map[string]string, names ...string) *Endpoint {
	for _, n := range names {
		_, list, err := net.DefaultResolver.LookupSRV(ctx, n, "tcp", domain)
		if err != nil || len(list) == 0 {
			continue
		}
		// "." says that the service does not exist.
		if host := strings.TrimSuffix(list[0].Target, "."); host != "" && hostRe.MatchString(host) {
			return &Endpoint{Host: host, Port: int(list[0].Port), Security: security[n]}
		}
	}
	return nil
}

func usual(ctx context.Context, domain, name string, ways ...Endpoint) *Endpoint {
	for _, host := range []string{name + "." + domain, "mail." + domain} {
		if _, err := net.DefaultResolver.LookupHost(ctx, host); err != nil {
			continue
		}
		for _, e := range ways {
			dctx, cancel := context.WithTimeout(ctx, 2*time.Second)
			c, err := (&net.Dialer{Control: netguard.ControlPublic}).DialContext(dctx, "tcp", net.JoinHostPort(host, strconv.Itoa(e.Port)))
			cancel()
			if err == nil {
				c.Close()
				e.Host = host
				return &e
			}
		}
	}
	return nil
}

// Entered is an access somebody typed in.
type Entered struct {
	Address  string   `json:"address"`
	User     string   `json:"user"`
	Password string   `json:"password"`
	IMAP     Endpoint `json:"imap"`
	SMTP     Endpoint `json:"smtp"`
	// Checked: this server checks where every mail comes from and writes the
	// result into it. Without it no sender counts as confirmed.
	Checked bool `json:"checked"`
}

// Access is the credential the email plugin works with.
func (e Entered) Access() (address, token, baseURL string, err error) {
	if address, err = CleanAddress(e.Address); err != nil {
		return
	}
	user := strings.TrimSpace(e.User)
	if user == "" {
		user = address
	}
	if strings.ContainsAny(user, ": \r\n") || e.Password == "" || strings.ContainsAny(e.Password, "\r\n") {
		return "", "", "", errEntered
	}
	in, err := e.IMAP.url("imap", 993)
	if err != nil {
		return
	}
	out, err := e.SMTP.url("smtp", 587)
	if err != nil {
		return
	}
	if e.Checked {
		in += "?checks=all"
	}
	if !strings.EqualFold(user, address) {
		out += "?from=" + url.QueryEscape(address)
	}
	return address, user + ":" + e.Password, in + " " + out, nil
}

type enteredError string

func (e enteredError) Error() string { return string(e) }

const errEntered = enteredError("the user name or the password is missing")

func (e Endpoint) url(scheme string, port int) (string, error) {
	host := strings.TrimSpace(e.Host)
	if !hostRe.MatchString(host) {
		return "", enteredError("the " + strings.ToUpper(scheme) + " server is a host name")
	}
	switch e.Security {
	case "tls":
		scheme += "s"
	case "starttls":
	default:
		return "", enteredError("the connection is encrypted with tls or starttls")
	}
	if e.Port != 0 {
		port = e.Port
	}
	if port < 1 || port > 65535 {
		return "", enteredError("that is not a port")
	}
	return scheme + "://" + net.JoinHostPort(host, strconv.Itoa(port)), nil
}
