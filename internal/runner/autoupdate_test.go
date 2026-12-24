package runner

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
)

func TestNewerRelease(t *testing.T) {
	for _, tc := range []struct {
		a, b string
		want bool
	}{
		{"v0.10.0", "v0.9.3", true},
		{"v0.9.3", "v0.10.0", false},
		{"v1.0.0", "v1.0.0", false},
		{"v1.0.0", "v1.0.0-rc1", true},
		{"v1.0.0-rc1", "v1.0.0", false},
		{"v1.0.0-rc2", "v1.0.0-rc1", false},
		{"v1.1.0-rc1", "v1.0.0", true},
		{"", "v1.0.0", false},
		{"main", "v1.0.0", false},
	} {
		if got := newerRelease(tc.a, tc.b); got != tc.want {
			t.Errorf("newerRelease(%q, %q) = %v", tc.a, tc.b, got)
		}
	}
}

// Asked is counted through AutoTarget: it is the last question before the host
// is told.
func TestWhoUpdatesItself(t *testing.T) {
	const release = "v1.0.0 (abc1234, 2026-09-02T00:00:00Z, go1.26)"
	able := []string{FeatureSelfUpdate}
	for _, tc := range []struct {
		name     string
		version  string
		features []string
		planned  string
		off      bool
		builtin  bool
		want     bool
	}{
		{name: "an older release", version: release, features: able, want: true},
		{name: "already there", version: "v2.0.0", features: able},
		{name: "ahead of the server", version: "v3.0.0", features: able},
		{name: "a build by hand", version: "v1.0.0-5-gabc1234", features: able},
		{name: "a dirty build", version: "v1.0.0 (abc1234-dirty)", features: able},
		{name: "no version at all", version: "dev", features: able},
		{name: "switched off", version: release, features: able, off: true},
		{name: "cannot replace itself", version: release},
		{name: "the built-in one", version: release, features: able, builtin: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p := NewPool(quietLog())
			p.AutoUpdate = func(context.Context, uuid.UUID) (bool, error) { return !tc.off, nil }
			p.AutoTarget = func(context.Context) string { return "v2.0.0" }
			c := &conn{pool: p, runnerID: uuid.New(), orgID: uuid.New(), version: tc.version, features: tc.features, builtin: tc.builtin}
			c.runPlannedUpdate(context.Background())
			// The host is not in the pool, so an attempt fails — and is
			// remembered, which is what shows that there was one.
			if got := p.autoAttemptOf(c.runnerID).tries == 1; got != tc.want {
				t.Fatalf("attempted: %v, expected %v", got, tc.want)
			}
		})
	}
}

// What somebody asked for goes first, and it alone.
func TestAPlanGoesBeforeTheAutomaticUpdate(t *testing.T) {
	p := NewPool(quietLog())
	p.PlannedUpdate = func(context.Context, uuid.UUID) (string, error) { return "v1.5.0", nil }
	p.AutoUpdate = func(context.Context, uuid.UUID) (bool, error) {
		t.Error("asked although a version is planned")
		return true, nil
	}
	p.AutoTarget = func(context.Context) string { return "v2.0.0" }
	c := &conn{pool: p, runnerID: uuid.New(), orgID: uuid.New(), version: "v1.0.0", features: []string{FeatureSelfUpdate}}
	c.runPlannedUpdate(context.Background())
}

// A host that restarts and comes back with its old version is a new
// connection. The brake must not begin again with it.
func TestAFailedAttemptIsRememberedAcrossConnections(t *testing.T) {
	p := NewPool(quietLog())
	p.AutoUpdate = func(context.Context, uuid.UUID) (bool, error) { return true, nil }
	p.AutoTarget = func(context.Context) string { return "v2.0.0" }
	id, org := uuid.New(), uuid.New()
	connect := func() {
		c := &conn{pool: p, runnerID: id, orgID: org, version: "v1.0.0", features: []string{FeatureSelfUpdate}}
		c.runPlannedUpdate(context.Background())
	}
	connect()
	connect()
	if a := p.autoAttemptOf(id); a.tries != 1 || a.err == "" {
		t.Fatalf("the second connection tried again at once: %+v", a)
	}
	p.mu.Lock()
	a := p.auto[id]
	a.at = time.Now().Add(-autoRetry - time.Minute)
	p.auto[id] = a
	p.mu.Unlock()
	connect()
	if a := p.autoAttemptOf(id); a.tries != 2 || a.wait() != 2*autoRetry {
		t.Fatalf("after the wait it tries again, and waits longer then: %+v", a)
	}
	if w := (autoAttempt{tries: 40}).wait(); w != autoRetryMax {
		t.Fatalf("the wait is bounded: %v", w)
	}
}

func TestTheTargetOfTheAutomaticUpdate(t *testing.T) {
	ctx := context.Background()
	asked := 0
	latest := func(context.Context) (string, error) { asked++; return "v2.0.0", nil }

	if v := autoTarget("v1.4.0", "", latest)(ctx); v != "v1.4.0" || asked != 0 {
		t.Errorf("a released server is the answer itself: %q, asked %d", v, asked)
	}
	if v := autoTarget("", "https://builds.example.org", latest)(ctx); v != "" || asked != 0 {
		t.Errorf("nobody knows what lies at an address of the operator's own: %q, asked %d", v, asked)
	}
	newest := autoTarget("", "", latest)
	if newest(ctx) != "v2.0.0" || newest(ctx) != "v2.0.0" || asked != 1 {
		t.Errorf("the newest release is asked for once and kept: asked %d", asked)
	}
	failed := 0
	broken := autoTarget("", "", func(context.Context) (string, error) { failed++; return "", errors.New("offline") })
	if broken(ctx) != "" || broken(ctx) != "" || failed != 1 {
		t.Errorf("without an answer nothing happens, and nobody asks on every beat: %d", failed)
	}
}

// The runner in the desktop app and the one on Kubernetes do not offer to
// replace their own file, and do not do it when told to.
func TestAPackagedRunnerDoesNotReplaceItself(t *testing.T) {
	n := NewNode(uuid.New(), uuid.New(), &Docker{DataDir: t.TempDir()}, quietLog())
	if !slices.Contains(n.features(), FeatureSelfUpdate) {
		t.Fatal("an ordinary runner can update itself")
	}
	n.Packaged = true
	if slices.Contains(n.features(), FeatureSelfUpdate) {
		t.Error("a packaged runner must not announce it")
	}
	res := n.updateSelf(context.Background(), Update{Version: "v9.9.9", BaseURL: "http://127.0.0.1:1"})
	if !strings.Contains(res.Err, "together with") || res.Restarting {
		t.Errorf("it has to refuse before it downloads anything: %+v", res)
	}
}
