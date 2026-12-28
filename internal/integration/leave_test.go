package integration

import (
	"context"
	"net/http"
	"testing"

	"covey/internal/accounts"
	"covey/internal/settings"
)

// The way in for somebody who knows nobody here, and the way out again
// (#1000, #1001): register on an open instance, confirm, work in one's own
// workspace, and delete the account with all that is in it.
func TestRegisterOnAnOpenInstanceAndLeaveAgain(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	smtp := s.workingMailer(t)
	if err := s.settings.Set(ctx, settings.SignupMode, settings.ModeOpen, nil); err != nil {
		t.Fatal(err)
	}
	const email, password = "bea@example.org", "long-enough-password"
	res := s.postJSON(t, "/api/v1/public/signup", map[string]any{"email": email, "display_name": "Bea", "password": password, "lang": "en"})
	res.Body.Close()
	if res.StatusCode != http.StatusCreated {
		t.Fatalf("registration without a code on an open instance: %d", res.StatusCode)
	}
	_, _, msg := smtp.snapshot()
	c := &apiClient{t: t, base: s.http.URL, http: &http.Client{Jar: newJar()}}
	c.expect(http.MethodPost, "/api/v1/public/verify", map[string]string{"token": tokenOf(t, linkIn(t, msg, "/verify"))}, http.StatusOK)

	me := c.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK)
	if me["Personal"] != true {
		t.Fatalf("a new account starts in its own workspace: %v", me)
	}
	c.expect(http.MethodPost, "/api/v1/platform/orgs", map[string]string{"name": "Mine"}, http.StatusNotFound)
	org := workspaceOf(t, s, email)

	const path = "/api/v1/me/account/delete"
	c.expect(http.MethodPost, path, map[string]string{"password": "a wrong one"}, http.StatusForbidden)
	if _, err := accounts.New(s.pool).ByEmail(ctx, email); err != nil {
		t.Fatalf("a wrong password deleted the account: %v", err)
	}
	c.expect(http.MethodPost, path, map[string]string{"password": password}, http.StatusOK)
	c.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusUnauthorized)
	var left int
	if err := s.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM accounts WHERE email=$1)
		+ (SELECT count(*) FROM organizations WHERE id=$2) + (SELECT count(*) FROM agents WHERE org_id=$2)`, email, org).Scan(&left); err != nil || left != 0 {
		t.Fatalf("left behind: %d (%v)", left, err)
	}
}

// A member of an organisation does not delete themselves out of it, and
// nothing is taken from them by the attempt.
func TestAMemberLeavesThroughTheAdministrator(t *testing.T) {
	s := newStack(t)
	c, org := enter(t, s, "admin@test.local", "admin-passwort")
	c.expect(http.MethodPost, "/api/v1/me/account/delete", map[string]string{"password": "admin-passwort"}, http.StatusConflict)
	if workspaceOf(t, s, "admin@test.local") != org {
		t.Fatal("the workspace is gone")
	}
}
