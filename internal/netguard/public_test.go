package netguard

import (
	"context"
	"errors"
	"net"
	"testing"
)

// TestPublicRefusesInternalNetworks is #948: a personal workspace reaches the
// internet and nothing of the network the platform stands in.
func TestPublicRefusesInternalNetworks(t *testing.T) {
	for ip, want := range map[string]bool{
		"127.0.0.1": true, "169.254.169.254": true, "10.1.2.3": true, "172.17.0.1": true,
		"192.168.1.10": true, "100.64.0.1": true, "fd00::1": true, "::ffff:10.0.0.1": true,
		"64:ff9b::a00:1": true, "2002:a00:1::": true,
		"93.184.216.34": false, "2606:4700::1111": false,
	} {
		if got := RefusedPublic(net.ParseIP(ip)); got != want {
			t.Errorf("RefusedPublic(%s) = %v, expected %v", ip, got, want)
		}
	}
	ctx := GuardPublic(context.Background())
	for _, raw := range []string{"https://10.0.0.5/api", "10.0.0.5:993", "imap://192.168.1.4"} {
		if err := CheckURL(ctx, raw); !errors.Is(err, ErrRefused) {
			t.Errorf("CheckURL(%s) = %v, expected ErrRefused", raw, err)
		}
	}
	if err := CheckURL(Guard(ctx), "https://10.0.0.5"); !errors.Is(err, ErrRefused) {
		t.Errorf("a later Guard loosened the mark: %v", err)
	}
	if err := CheckURL(Guard(context.Background()), "https://10.0.0.5"); err != nil {
		t.Errorf("an organisation's own network has to stay reachable: %v", err)
	}
}
