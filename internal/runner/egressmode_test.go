package runner

import "testing"

// The handshake says how a host keeps its sandboxes to their allowlists
// (#448), from the same settings that decide it.
func TestEgressModeFollowsTheDockerSettings(t *testing.T) {
	for _, c := range []struct {
		d    *Docker
		want string
	}{
		{&Docker{}, EgressOff},
		{&Docker{EgressProxyURL: "http://host.docker.internal:8495"}, EgressProxy},
		{&Docker{EgressIsolation: "network", EgressProxyImage: "covey-egress:latest"}, EgressNetwork},
		// network without its proxy image enforces nothing yet.
		{&Docker{EgressIsolation: "network"}, EgressOff},
		{nil, ""},
	} {
		if got := c.d.EgressMode(); got != c.want {
			t.Errorf("%+v: %q, want %q", c.d, got, c.want)
		}
	}
}
