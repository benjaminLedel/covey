package daemon

import "testing"

func TestAnonymousIdentityFailsTheProbe(t *testing.T) {
	for _, id := range []string{
		"Anonymous · Server/Data Center",
		"anonymous",
		"Anonymous User (none) · Cloud",
	} {
		if CheckProbeIdentity(id) == nil {
			t.Errorf("%q names nobody and must fail the test", id)
		}
	}
	for _, id := range []string{
		"",
		"Ada Lovelace (ada@example.org) · Cloud",
		"anonymous-bot",
		"Anonymousson · Cloud",
	} {
		if err := CheckProbeIdentity(id); err != nil {
			t.Errorf("%q is somebody (or unknown) and must pass: %v", id, err)
		}
	}
}
