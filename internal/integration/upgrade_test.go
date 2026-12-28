package integration

import (
	"context"
	"net/http"
	"strings"
	"testing"

	"covey/internal/settings"
)

// Asking for more than a personal workspace has (#1000).

// As shipped there is no upgrade: a self-hosted instance shows none, and the
// endpoint does not exist for anybody who tries.
func TestNoUpgradeUntilTheOperatorNamesAnAddress(t *testing.T) {
	s := newStack(t)
	s.workingMailer(t)
	c, _ := enter(t, s, "admin@test.local", "admin-passwort")
	if got := c.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK); got["upgrade"] != false {
		t.Fatalf("offered without an address: %v", got)
	}
	c.expect(http.MethodPost, "/api/v1/me/workspace/upgrade", map[string]string{"note": "more"}, http.StatusNotFound)
	if err := s.settings.Set(context.Background(), settings.PersonalUpgradeContact, "not an address", nil); err == nil {
		t.Fatal("took something that is no address")
	}
}

func TestUpgradeRequestReachesTheOperatorOnce(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	operator(t, s)
	smtp := s.workingMailer(t)
	if err := s.settings.Set(ctx, settings.PersonalUpgradeContact, "ops@example.org", nil); err != nil {
		t.Fatal(err)
	}
	c, org := enter(t, s, "admin@test.local", "admin-passwort")
	const path = "/api/v1/me/workspace/upgrade"

	c.expect(http.MethodPost, path, map[string]string{"note": strings.Repeat("x", 501)}, http.StatusBadRequest)
	c.expect(http.MethodPost, path, map[string]string{"note": "Five agents {{site}} <b>please</b>"}, http.StatusCreated)
	smtp.mu.Lock()
	rcpts, data := strings.Join(smtp.rcpts, " "), smtp.data
	smtp.mu.Unlock()
	if !strings.Contains(rcpts, "ops@example.org") || !strings.Contains(data, "admin@test.local") {
		t.Fatalf("the mail: to %q\n%s", rcpts, data)
	}
	plain, html, ok := strings.Cut(data, "text/html")
	if !ok || !strings.Contains(plain, "{{site}} <b>please</b>") {
		t.Fatalf("the note as it was written: %s", plain)
	}
	if strings.Contains(html, "<b>please") || !strings.Contains(html, "&lt;b&gt;please") {
		t.Fatal("the note stands in the mail as markup")
	}
	c.expect(http.MethodPost, path, map[string]string{}, http.StatusConflict)
	if got := c.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK); got["upgrade"] != true || got["upgrade_at"] == nil {
		t.Fatalf("what the person sees: %v", got)
	}
	list := c.expectList(http.MethodGet, "/api/v1/platform/workspaces", nil, http.StatusOK)
	if len(list) != 1 || !strings.HasPrefix(list[0]["upgrade_note"].(string), "Five agents") {
		t.Fatalf("what the operator sees: %v", list)
	}

	// The answer: a number of agents of its own. It clears the request.
	limits := "/api/v1/platform/workspaces/" + org.String()
	c.expect(http.MethodPatch, limits, map[string]any{"max_agents": 1.5}, http.StatusBadRequest)
	c.expect(http.MethodPatch, limits, map[string]any{}, http.StatusBadRequest)
	c.expect(http.MethodPatch, limits, map[string]any{"max_agents": 5}, http.StatusOK)
	got := c.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK)
	if got["max_agents"] != float64(5) || got["upgrade_at"] != nil {
		t.Fatalf("after the answer: %v", got)
	}
	for i := range 4 {
		c.expect(http.MethodPost, "/api/v1/agents", map[string]string{"slug": "more-" + string(rune('a'+i)), "display_name": "More"}, http.StatusCreated)
	}
	c.expect(http.MethodPost, "/api/v1/agents", map[string]string{"slug": "sixth", "display_name": "Sixth"}, http.StatusConflict)
}

// A mail that does not go out leaves nothing behind that says it did.
func TestUpgradeRequestThatCannotBeSentCanBeSentAgain(t *testing.T) {
	s := newStack(t)
	smtp := s.workingMailer(t)
	if err := s.settings.Set(context.Background(), settings.PersonalUpgradeContact, "ops@example.org", nil); err != nil {
		t.Fatal(err)
	}
	c, _ := enter(t, s, "admin@test.local", "admin-passwort")
	_ = smtp.ln.Close()
	c.expect(http.MethodPost, "/api/v1/me/workspace/upgrade", map[string]string{}, http.StatusServiceUnavailable)
	if got := c.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK); got["upgrade_at"] != nil {
		t.Fatalf("a request nobody got: %v", got)
	}
}
