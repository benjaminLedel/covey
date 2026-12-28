package integration

import (
	"net/http"
	"testing"
)

// TestTheLevelBelongsToTheAccount (#931): empty until chosen, kept with the
// account, and only one of the three.
func TestTheLevelBelongsToTheAccount(t *testing.T) {
	s := newStack(t)
	admin := teamLogin(t, s)
	level := func() string {
		t.Helper()
		got, ok := admin.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK)["Level"].(string)
		if !ok {
			t.Fatal("the answer names the level")
		}
		return got
	}
	if got := level(); got != "" {
		t.Fatalf("nobody chose yet: %q", got)
	}
	admin.expect(http.MethodPut, "/api/v1/auth/me/level", map[string]any{"level": "expert"}, http.StatusBadRequest)
	admin.expect(http.MethodPut, "/api/v1/auth/me/level", map[string]any{"level": "tech"}, http.StatusNoContent)
	if got := level(); got != "tech" {
		t.Fatalf("the choice is kept: %q", got)
	}

	// The conversations have a choice of their own (#960). Left out it stays.
	put := func(body map[string]any, want int) {
		t.Helper()
		admin.expect(http.MethodPut, "/api/v1/auth/me/level", body, want)
	}
	chat := func() any { return admin.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK)["ChatLevel"] }
	if got := chat(); got != "" {
		t.Fatalf("they follow the level: %v", got)
	}
	put(map[string]any{"level": "tech", "chat": "loud"}, http.StatusBadRequest)
	put(map[string]any{"level": "tech", "chat": "simple"}, http.StatusNoContent)
	put(map[string]any{"level": "tech"}, http.StatusNoContent)
	if got := chat(); got != "simple" {
		t.Fatalf("the choice for the conversations: %v", got)
	}
}
