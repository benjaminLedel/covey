package egress

import (
	"covey/internal/netguard"
	"errors"
	"testing"
)

func TestRestrictedDestinations(t *testing.T) {
	for _, bad := range []string{"", "10.96.0.1", "127.0.0.1", "::ffff:10.0.0.1", "fc00::1", "not-an-ip", "169.254.169.254",
		"100.64.0.0", "100.127.255.255", "::ffff:100.64.0.1", "64:ff9b::1", "64:ff9b::a00:1"} {
		if _, err := NewRestricted(nil, nil, bad); err == nil {
			t.Errorf("accepted %q", bad)
		}
	}
	p, err := NewRestricted(nil, nil, "192.0.2.1,2001:db8::1")
	if err != nil {
		t.Fatal(err)
	}
	if p.transport == upstreamTransport || p.dialer == upstreamDialer {
		t.Fatal("shared transport")
	}
	for _, addr := range []string{"192.0.2.1:443", "[2001:db8::1]:80"} {
		if err := p.dialer.Control("tcp", addr, nil); err != nil {
			t.Fatal(err)
		}
	}
	for _, addr := range []string{"192.0.2.1:6443", "192.0.2.2:443", "10.96.0.1:443", "[::1]:80"} {
		if !errors.Is(p.dialer.Control("tcp", addr, nil), netguard.ErrRefused) {
			t.Fatalf("allowed %s", addr)
		}
	}
}
