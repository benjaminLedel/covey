package egress

import (
	"context"
	"errors"
	"slices"
	"testing"

	"covey/internal/netguard"
)

// TestPublicOnly is #948: an agent of a personal workspace reaches every name
// and no internal address, except what the operator allowed for all sandboxes.
func TestPublicOnly(t *testing.T) {
	if err := netguard.SetAllow(""); err != nil {
		t.Fatal(err)
	}
	p := New(nil, nil)
	open := NewAllowlist([]string{MatchAll})
	public := NewAllowlist([]string{MatchAll, PublicOnly})
	public.base = NewAllowlist([]string{"covey.example.org"})

	if !public.Allows("example.com:443") {
		t.Error("the internet has to stay open")
	}
	d, tr := p.way(public, "10.0.0.5:80")
	if _, err := d.DialContext(context.Background(), "tcp", "10.0.0.5:80"); !errors.Is(err, netguard.ErrRefused) {
		t.Errorf("CONNECT to an internal address: %v, expected ErrRefused", err)
	}
	if tr != publicTransport {
		t.Error("plain HTTP takes the unchecked transport")
	}
	if d, _ := p.way(public, "covey.example.org:443"); d != upstreamDialer {
		t.Error("the operator's own hosts stay reachable")
	}
	if d, _ := p.way(open, "10.0.0.5:80"); d != upstreamDialer {
		t.Error("an organisation keeps its own network")
	}
}

// A proxy from before the condition would open everything and ignore it.
func TestForProxyIsFailClosed(t *testing.T) {
	list := []string{MatchAll, PublicOnly}
	if got := ForProxy(list, false); len(got) != 0 {
		t.Errorf("an old proxy got %v", got)
	}
	if got := ForProxy(list, true); !slices.Equal(got, list) {
		t.Errorf("a current proxy got %v", got)
	}
	if got := ForProxy([]string{MatchAll}, false); !slices.Equal(got, []string{MatchAll}) {
		t.Errorf("an organisation's open list changed: %v", got)
	}
}
