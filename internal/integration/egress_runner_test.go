package integration

import (
	"context"
	"net/http"
	"strings"
	"testing"
	"time"

	"covey/internal/config"
	"covey/internal/doctor"
)

// A registered runner says how it enforces egress, and the installation stops
// claiming "enforced" for a host that lets everything out (#448): the status
// names it, and so does `covey doctor`.
func TestARunnerThatDoesNotEnforceEgressIsNamed(t *testing.T) {
	dir := t.TempDir()
	s, pool, _ := remoteStack(t, dir)
	// A runner without a proxy: its sandboxes reach any host.
	runnerID := connectRemoteRunner(t, s, pool, dir, nil)
	var egress string
	waitFor(t, "the runner's egress on record", 10*time.Second, func() bool {
		_ = s.pool.QueryRow(context.Background(), `SELECT egress FROM runners WHERE id=$1`, runnerID).Scan(&egress)
		return egress != ""
	})
	if egress != "off" {
		t.Fatalf("a runner without a proxy reports %q", egress)
	}
	if l := pool.LiveFor(s.orgID)[runnerID]; l.Egress != "off" {
		t.Errorf("the live view says %q", l.Egress)
	}

	admin := login(t, s, "admin@test.local", "admin-passwort")
	st := admin.expect(http.MethodGet, "/api/v1/egress", nil, http.StatusOK)
	runners, _ := st["runners"].([]any)
	if len(runners) != 1 {
		t.Fatalf("the status lists the organisation's runners: %v", st["runners"])
	}
	r := runners[0].(map[string]any)
	if r["egress"] != "off" || r["enforced"] != false || r["id"] != runnerID.String() {
		t.Fatalf("the runner as the status names it: %v", r)
	}

	var found *doctor.Finding
	for _, f := range doctor.RunWith(t.Context(), config.Config{}, s.pool).Findings {
		if f.What == "runner egress" {
			f := f
			found = &f
		}
	}
	if found == nil || found.OK || !strings.Contains(found.Detail, "NOT enforced") || !strings.Contains(found.Detail, "Build host") {
		t.Fatalf("the doctor names the host: %+v", found)
	}

	// Once it enforces, it is reported as such.
	if _, err := s.pool.Exec(context.Background(), `UPDATE runners SET egress='network' WHERE id=$1`, runnerID); err != nil {
		t.Fatal(err)
	}
	for _, f := range doctor.RunWith(t.Context(), config.Config{}, s.pool).Findings {
		if f.What == "runner egress" && !f.OK {
			t.Fatalf("an enforcing runner still named: %+v", f)
		}
	}
}
