package integration

import (
	"strings"
	"testing"

	"covey/internal/config"
	"covey/internal/doctor"
)

// The instance that is the push relay and points its own relay at itself
// sends nothing; `covey doctor` names that instead of saying "ok" (#489).
func TestDoctorNamesAPushRelayThatIsItself(t *testing.T) {
	s := newStack(t)
	find := func(cfg config.Config) doctor.Finding {
		t.Helper()
		for _, f := range doctor.RunWith(t.Context(), cfg, s.pool).Findings {
			if f.What == "push" {
				return f
			}
		}
		t.Fatal("the doctor says nothing about push")
		return doctor.Finding{}
	}
	if f := find(config.Config{PublicURL: "https://covey.example.org"}); !f.OK || !strings.Contains(f.Detail, "relay") {
		t.Fatalf("another instance's relay is fine: %+v", f)
	}
	if _, err := s.pool.Exec(t.Context(), `INSERT INTO system_settings (key, value, updated_at)
		VALUES ('push.mode','relay',now()), ('push.relay_url','https://app.covey.work',now())
		ON CONFLICT (key) DO UPDATE SET value=EXCLUDED.value`); err != nil {
		t.Fatal(err)
	}
	f := find(config.Config{PublicURL: "https://app.covey.work/"})
	if f.OK || !strings.Contains(f.Detail, "this installation itself") || f.Remedy == "" {
		t.Fatalf("a relay to itself has to be named, with a way out: %+v", f)
	}
}
