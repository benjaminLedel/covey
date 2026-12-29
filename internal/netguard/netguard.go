// Package netguard keeps the control plane's requests to addresses an
// organisation configured out of the host it runs on (#692).
//
// An organisation admin enters URLs — a target system's base URL, an MCP
// server, a voice provider — and the control plane fetches them: to test a
// connection, to list tools, to check a credential every day. Unchecked, such
// a URL can point at the host's loopback services or at the link-local cloud
// metadata endpoint, and the answer comes back in an error message.
//
// What is refused: loopback, link-local, unspecified and multicast addresses.
// Private ranges stay reachable — a self-hosted Zammad or GitLab in the
// company network is the normal case, not an attack. An operator whose target
// genuinely runs on the same host (a local demo double) names it in
// COVEY_OUTBOUND_ALLOW.
//
// The check happens at dial time, against the address the connection really
// goes to, so neither a redirect nor a DNS answer that changes between a check
// and the request gets around it. It applies to requests whose context is
// marked with Guard; everything else — the sandbox, the platform's own
// fetches — is untouched. The egress proxy applies the same check to every
// connection it makes for a sandbox (Control), with the same exceptions.
package netguard

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"
)

type guardKey struct{}

// The two marks: an organisation's URL may lead into the operator's network, a
// personal workspace's (#948) only to the internet. Its owner is whoever has
// an account, not somebody who administers anything there.
type level int

const (
	hostOnly level = iota + 1
	publicOnly
)

// Guard marks ctx: requests made with it may not reach a refused address.
func Guard(ctx context.Context) context.Context {
	if levelOf(ctx) == publicOnly {
		return ctx
	}
	return context.WithValue(ctx, guardKey{}, hostOnly)
}

// GuardPublic marks ctx as Guard does and refuses private networks as well. A
// later Guard does not loosen it.
func GuardPublic(ctx context.Context) context.Context {
	return context.WithValue(ctx, guardKey{}, publicOnly)
}

func levelOf(ctx context.Context) level {
	v, _ := ctx.Value(guardKey{}).(level)
	return v
}

func refused(ctx context.Context, ip net.IP) bool {
	if levelOf(ctx) == publicOnly {
		return RefusedPublic(ip)
	}
	return Refused(ip)
}

func guarded(ctx context.Context) bool {
	return levelOf(ctx) != 0
}

// ErrRefused is the answer for a destination on the host itself.
var ErrRefused = errors.New("destination refused: loopback, link-local and multicast addresses are not reachable from organisation settings (an operator allows them with COVEY_OUTBOUND_ALLOW)")

var (
	allowMu sync.RWMutex
	allow   []*net.IPNet
)

// SetAllow sets the operator's exceptions: CIDRs or single addresses,
// comma-separated (COVEY_OUTBOUND_ALLOW). Invalid entries are reported.
func SetAllow(spec string) error {
	var nets []*net.IPNet
	var bad []string
	for _, item := range strings.Split(spec, ",") {
		item = strings.TrimSpace(item)
		if item == "" {
			continue
		}
		if !strings.Contains(item, "/") {
			if ip := net.ParseIP(item); ip != nil {
				bits := 32
				if ip.To4() == nil {
					bits = 128
				}
				item = fmt.Sprintf("%s/%d", item, bits)
			}
		}
		_, n, err := net.ParseCIDR(item)
		if err != nil {
			bad = append(bad, item)
			continue
		}
		nets = append(nets, n)
	}
	allowMu.Lock()
	allow = nets
	allowMu.Unlock()
	if len(bad) > 0 {
		return fmt.Errorf("COVEY_OUTBOUND_ALLOW: not an address or CIDR: %s", strings.Join(bad, ", "))
	}
	return nil
}

// Refused tells whether ip is an address on the host itself or otherwise not
// a destination for an organisation-configured URL.
func Refused(ip net.IP) bool { return !excepted(ip) && ownHost(ip) }

// internal are the ranges beyond ip.IsPrivate that lead into a network rather
// than onto the internet: shared address space, benchmarking, "this network",
// IETF assignments, and the IPv6 forms that carry an IPv4 address.
var internal = func() (out []*net.IPNet) {
	for _, c := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "198.18.0.0/15", "240.0.0.0/4",
		"64:ff9b::/96", "64:ff9b:1::/48", "2002::/16", "fec0::/10"} {
		_, n, _ := net.ParseCIDR(c)
		out = append(out, n)
	}
	return out
}()

// RefusedPublic refuses everything that is not on the public internet.
func RefusedPublic(ip net.IP) bool {
	if excepted(ip) {
		return false
	}
	if ownHost(ip) || ip.IsPrivate() {
		return true
	}
	for _, n := range internal {
		if n.Contains(ip) {
			return true
		}
	}
	return false
}

func excepted(ip net.IP) bool {
	allowMu.RLock()
	defer allowMu.RUnlock()
	for _, n := range allow {
		if n.Contains(ip) {
			return true
		}
	}
	return false
}

func ownHost(ip net.IP) bool {
	return ip.IsLoopback() || ip.IsUnspecified() || ip.IsLinkLocalUnicast() ||
		ip.IsLinkLocalMulticast() || ip.IsInterfaceLocalMulticast() || ip.IsMulticast()
}

// CheckURL resolves the host of raw and refuses it if any address it resolves
// to is refused. For callers that cannot put the guard into the client a
// request goes through — the dial-time check stays the real one.
//
// raw may name several addresses, separated the way the email plugin takes
// them ("imaps://imap.example.com smtp://smtp.example.com"); each is checked.
func CheckURL(ctx context.Context, raw string) error {
	for _, one := range strings.FieldsFunc(raw, func(r rune) bool { return unicode.IsSpace(r) || r == ';' || r == ',' }) {
		if err := checkURL(ctx, one); err != nil {
			return err
		}
	}
	return nil
}

func checkURL(ctx context.Context, raw string) error {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" {
		// "imap.example.com:993" is an address too.
		u, err = url.Parse("//" + raw)
	}
	if err != nil || u.Hostname() == "" {
		return nil // not a URL; the plugin says what is wrong with it
	}
	host := u.Hostname()
	if ip := net.ParseIP(host); ip != nil {
		if refused(ctx, ip) {
			return ErrRefused
		}
		return nil
	}
	addrs, err := net.DefaultResolver.LookupIPAddr(ctx, host)
	if err != nil {
		return nil // unreachable anyway; the request reports it
	}
	for _, a := range addrs {
		if refused(ctx, a.IP) {
			return ErrRefused
		}
	}
	return nil
}

// dialer checks the address it is about to connect to, when the request's
// context carries the guard.
var dialer = &net.Dialer{Timeout: 30 * time.Second, KeepAlive: 30 * time.Second}

func dialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	if !guarded(ctx) {
		return dialer.DialContext(ctx, network, addr)
	}
	d := *dialer
	d.Control = Control
	if levelOf(ctx) == publicOnly {
		d.Control = ControlPublic
	}
	return d.DialContext(ctx, network, addr)
}

// Control is a net.Dialer.Control hook that refuses a connection to a refused
// address. It runs after name resolution, on the address the socket is about
// to connect to — the egress proxy dials with it too (#705).
func Control(_, address string, _ syscall.RawConn) error { return control(address, Refused) }

// ControlPublic is Control for a connection that may only go to the internet.
func ControlPublic(_, address string, _ syscall.RawConn) error {
	return control(address, RefusedPublic)
}

func control(address string, no func(net.IP) bool) error {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return err
	}
	if ip := net.ParseIP(host); ip == nil || no(ip) {
		return ErrRefused
	}
	return nil
}

var (
	transportOnce sync.Once
	transport     *http.Transport
	transportPub  *http.Transport
)

// Transport is http.DefaultTransport with the dial-time check: unmarked
// requests behave exactly as before. Guarded transports never reuse a
// connection across the mark, because the mark decides at dial time and an
// idle connection was dialled without it — so marked requests do not share
// the pool with unmarked ones.
func Transport() http.RoundTripper {
	transportOnce.Do(func() {
		base := http.DefaultTransport.(*http.Transport).Clone()
		base.DialContext = dialContext
		base.Proxy = guardProxy(base.Proxy)
		transport = base
		transportPub = base.Clone()
	})
	return splitPool{plain: http.DefaultTransport, guarded: transport, public: transportPub}
}

// TransportTLS is Transport for a system with a TLS configuration of its own,
// such as a private certificate authority. It differs in whom it trusts and in
// nothing else: the proxy from the environment and the refused destinations
// apply as they do for every other request (#1006).
func TransportTLS(cfg *tls.Config) http.RoundTripper {
	base := http.DefaultTransport.(*http.Transport).Clone()
	base.TLSClientConfig = cfg
	base.DialContext = dialContext
	base.Proxy = guardProxy(base.Proxy)
	return splitPool{plain: base, guarded: base.Clone(), public: base.Clone()}
}

// guardProxy checks the destination of a guarded request before next hands it
// to a proxy. The dial-time check cannot: behind a proxy the address the socket
// connects to is the proxy's (#1008).
//
// A name is resolved here and again by the proxy, so an answer that changes in
// between is not caught, and a name this host cannot resolve is left to the
// proxy — behind one, that is ordinary. A numeric spelling of an address that
// Go does not read as one ("0xa9fea9fe") is refused instead: a proxy might.
func guardProxy(next func(*http.Request) (*url.URL, error)) func(*http.Request) (*url.URL, error) {
	return func(req *http.Request) (*url.URL, error) {
		if next == nil {
			return nil, nil
		}
		via, err := next(req)
		if err != nil || via == nil || !guarded(req.Context()) {
			return via, err
		}
		host := req.URL.Hostname()
		if net.ParseIP(host) == nil && numericHost(host) {
			return nil, ErrRefused
		}
		if err := checkURL(req.Context(), req.URL.String()); err != nil {
			return nil, err
		}
		return via, nil
	}
}

// numericHost says whether the last label of host is a number, decimal or hex.
// No top-level domain is one, so such a host can only be meant as an address.
func numericHost(host string) bool {
	host = strings.TrimSuffix(host, ".")
	last := strings.ToLower(host[strings.LastIndexByte(host, '.')+1:])
	digits := "0123456789"
	if strings.HasPrefix(last, "0x") {
		last, digits = last[2:], "0123456789abcdef"
		if last == "" {
			return true
		}
	}
	return last != "" && strings.Trim(last, digits) == ""
}

type splitPool struct {
	plain, guarded, public http.RoundTripper
}

func (s splitPool) RoundTrip(req *http.Request) (*http.Response, error) {
	if levelOf(req.Context()) == publicOnly {
		return s.public.RoundTrip(req)
	}
	if guarded(req.Context()) {
		return s.guarded.RoundTrip(req)
	}
	return s.plain.RoundTrip(req)
}
