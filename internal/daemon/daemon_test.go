package daemon

import (
	"log/slog"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Exercise the actual runtime subprocess across dispatches on one daemon.
// The daemon's inherited environment must never supply a missing slug.
func TestRunTaskAgentIdentity(t *testing.T) {
	t.Setenv("COVEY_AGENT_ID", "wrong-id")
	t.Setenv("COVEY_AGENT_SLUG", "stale")
	t.Setenv("COVEY_DAEMON_TOKEN", "daemon-only")
	t.Setenv("COVEY_WS_URL", "wss://example.org")
	bin, home := fakeClaude(t, `
printf '%s %s %s %s\n' "$COVEY_AGENT_ID" "${COVEY_AGENT_SLUG-unset}" \
  "${COVEY_DAEMON_TOKEN-unset}" "${COVEY_WS_URL-unset}" >> "$HOME/identity.txt"
echo '{"type":"result","subtype":"success","result":"done"}'`)
	const id = "c902502d-800e-40de-87ea-47bc068159bf"
	c := NewClient("", "", id, home, slog.Default())
	c.runtimes["claude-code"] = &ClaudeCode{Binary: bin}
	for _, slug := range []string{"agent1", "renamed", ""} {
		c.cfg = InjectConfig{Runtime: "claude-code", AgentSlug: slug}
		c.runTask(t.Context(), AssignTask{TaskID: "task", Title: "check identity"})
	}
	got, err := os.ReadFile(filepath.Join(home, "identity.txt"))
	if err != nil {
		t.Fatal(err)
	}
	want := id + " agent1 unset unset\n" + id + " renamed unset unset\n" + id + " unset unset unset\n"
	if string(got) != want {
		t.Fatalf("runtime identity across dispatches: got %q, want %q", got, want)
	}
}

// TestCredFreshExpiresWithTTL guards the bug this replaces: a credential (or,
// before the fix, a custom secret) cached for the whole life of a warm
// sandbox's daemon connection kept serving a rotated-away value for hours,
// because nothing ever checked how old the cache entry was.
func TestCredFreshExpiresWithTTL(t *testing.T) {
	c := &Client{
		creds:        map[string]InjectCredentials{},
		credsFetched: map[string]time.Time{},
	}

	c.creds["gitlab"] = InjectCredentials{Granted: true, Token: "tok", TTLSecs: 60}
	c.credsFetched["gitlab"] = time.Now()
	if !c.credFresh("gitlab") {
		t.Fatal("a credential fetched just now, with a 60s TTL, must be fresh")
	}

	c.credsFetched["gitlab"] = time.Now().Add(-61 * time.Second)
	if c.credFresh("gitlab") {
		t.Fatal("a credential older than its own TTL must not be fresh")
	}
}

// TestCredFreshWithoutTTLNeverCaches: a credential granted without a TTL must
// not be treated as cacheable forever either — the failure mode this whole
// fix targets is exactly an indefinite cache.
func TestCredFreshWithoutTTLNeverCaches(t *testing.T) {
	c := &Client{
		creds:        map[string]InjectCredentials{"gitlab": {Granted: true, Token: "tok"}},
		credsFetched: map[string]time.Time{"gitlab": time.Now()},
	}
	if c.credFresh("gitlab") {
		t.Fatal("a credential with TTLSecs<=0 must never be reused from cache")
	}
}

// TestCredFreshUnknownSystem: nothing cached yet is, trivially, not fresh.
func TestCredFreshUnknownSystem(t *testing.T) {
	c := &Client{
		creds:        map[string]InjectCredentials{},
		credsFetched: map[string]time.Time{},
	}
	if c.credFresh("unknown") {
		t.Fatal("an uncached system must not report fresh")
	}
}
