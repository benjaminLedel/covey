package integration

import (
	"context"
	"net/http"
	"testing"

	"covey/internal/settings"
)

// Inviting somebody into an organisation (#1026): nothing happens to the
// person until they accept, and a link works once.
func TestInvitation(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	s.alsSystemadmin(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPost, "/api/v1/platform/orgs", map[string]string{
		"name": "Second Org", "admin_email": "chef@second.local", "admin_name": "Chef", "admin_password": "chef-passwort",
	}, http.StatusCreated)
	chef := login(t, s, "chef@second.local", "chef-passwort")
	second := chef.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK)["OrgID"].(string)
	const path = "/api/v1/org/invitations"
	invite := func(email, role string) map[string]string {
		return map[string]string{"email": email, "role": role, "lang": "en"}
	}

	// Without mail there is no invitation, and none is left behind.
	chef.expect(http.MethodPost, path, invite("anna@test.local", "member"), http.StatusServiceUnavailable)
	smtp := s.workingMailer(t)
	if err := s.settings.Set(ctx, settings.SiteURL, "https://covey.example.test", nil); err != nil {
		t.Fatal(err)
	}
	token := func() string {
		t.Helper()
		_, _, mail := smtp.snapshot()
		return tokenOf(t, linkIn(t, mail, "/invite"))
	}

	chef.expect(http.MethodPost, path, invite("not an address", "member"), http.StatusBadRequest)
	chef.expect(http.MethodPost, path, invite("anna@test.local", "boss"), http.StatusBadRequest)
	chef.expect(http.MethodPost, path, invite("chef@second.local", "member"), http.StatusConflict)

	s.mitglied(t, "anna@test.local", "Anna", "agent_owner", "anna-passwort")
	anna := login(t, s, "anna@test.local", "anna-passwort")
	anna.expect(http.MethodPost, path, invite("x@test.local", "org_admin"), http.StatusForbidden)

	// Inviting again replaces the first link.
	chef.expect(http.MethodPost, path, invite("Anna@Test.local", "org_admin"), http.StatusCreated)
	first := token()
	chef.expect(http.MethodPost, path, invite("anna@test.local", "member"), http.StatusCreated)
	link := token()
	if list := chef.expectList(http.MethodGet, path, nil, http.StatusOK); len(list) != 1 || list[0]["role"] != "member" {
		t.Fatalf("open invitations: %v", list)
	}
	if list := admin.expectList(http.MethodGet, path, nil, http.StatusOK); len(list) != 0 {
		t.Fatalf("another organisation sees them: %v", list)
	}
	show := func(tok string, want int) {
		t.Helper()
		res := s.postJSON(t, "/api/v1/public/invitation", map[string]string{"token": tok})
		res.Body.Close()
		if res.StatusCode != want {
			t.Fatalf("the link answers %d, expected %d", res.StatusCode, want)
		}
	}
	show(first, http.StatusGone)
	show(link, http.StatusOK)
	if seats := anna.expectList(http.MethodGet, "/api/v1/auth/memberships", nil, http.StatusOK); len(seats) != 2 {
		t.Fatalf("a seat without accepting: %v", seats)
	}

	// Without the link it is found by the address, and by nobody else's.
	mine := anna.expectList(http.MethodGet, "/api/v1/me/invitations", nil, http.StatusOK)
	if len(mine) != 1 || mine[0]["org_name"] != "Second Org" || mine[0]["invited_by"] != "Chef" {
		t.Fatalf("invitations of the address: %v", mine)
	}
	id := mine[0]["id"].(string)
	const accept = "/api/v1/me/invitations/accept"
	admin.expect(http.MethodPost, accept, map[string]string{"id": id}, http.StatusGone)
	admin.expect(http.MethodDelete, "/api/v1/me/invitations/"+id, nil, http.StatusGone)
	admin.expect(http.MethodDelete, path+"/"+id, nil, http.StatusNotFound)

	if got := anna.expect(http.MethodPost, accept, map[string]string{"id": id}, http.StatusOK); got["org_id"] != second {
		t.Fatalf("joined %v, expected %v", got["org_id"], second)
	}
	show(link, http.StatusGone)
	anna.expect(http.MethodPost, accept, map[string]string{"token": link}, http.StatusGone)
	if me := anna.expect(http.MethodPost, "/api/v1/auth/switch-org", map[string]string{"org_id": second}, http.StatusOK); me["Role"] != "member" {
		t.Fatalf("role %v, expected member", me["Role"])
	}

	// The link is enough for an account under another address.
	chef.expect(http.MethodPost, path, invite("hidden@relay.test", "auditor"), http.StatusCreated)
	link = token()
	s.mitglied(t, "ben@test.local", "Ben", "member", "ben-passwort")
	ben := login(t, s, "ben@test.local", "ben-passwort")
	if list := ben.expectList(http.MethodGet, "/api/v1/me/invitations", nil, http.StatusOK); len(list) != 0 {
		t.Fatalf("somebody else's invitation is listed: %v", list)
	}
	// An address nobody confirmed gets no seat, and the link survives.
	unconfirm := func(v string) {
		if _, err := s.pool.Exec(ctx, `UPDATE accounts SET email_verified_at=`+v+` WHERE email='ben@test.local'`); err != nil {
			t.Fatal(err)
		}
	}
	unconfirm("NULL")
	ben.expect(http.MethodPost, accept, map[string]string{"token": link}, http.StatusConflict)
	unconfirm("now()")
	ben.expect(http.MethodPost, accept, map[string]string{"token": link}, http.StatusOK)

	// Expired, declined and withdrawn ones are gone.
	chef.expect(http.MethodPost, path, invite("late@test.local", "member"), http.StatusCreated)
	link = token()
	if _, err := s.pool.Exec(ctx, `UPDATE org_invitations SET expires_at=now() - interval '1 minute'`); err != nil {
		t.Fatal(err)
	}
	show(link, http.StatusGone)
	admin.expect(http.MethodPost, accept, map[string]string{"token": link}, http.StatusGone)
	chef.expect(http.MethodPost, path, invite("admin@test.local", "member"), http.StatusCreated)
	mine = admin.expectList(http.MethodGet, "/api/v1/me/invitations", nil, http.StatusOK)
	admin.expect(http.MethodDelete, "/api/v1/me/invitations/"+mine[0]["id"].(string), nil, http.StatusOK)
	left := chef.expectList(http.MethodGet, path, nil, http.StatusOK)
	if len(left) != 1 || left[0]["email"] != "late@test.local" {
		t.Fatalf("left open: %v", left)
	}
	chef.expect(http.MethodDelete, path+"/"+left[0]["id"].(string), nil, http.StatusOK)

	// A personal workspace invites nobody: its owner is an org_admin there.
	for _, m := range anna.expectList(http.MethodGet, "/api/v1/auth/memberships", nil, http.StatusOK) {
		if m["personal"] == true {
			anna.expect(http.MethodPost, "/api/v1/auth/switch-org", map[string]string{"org_id": m["org_id"].(string)}, http.StatusOK)
		}
	}
	anna.expect(http.MethodPost, path, invite("x@test.local", "member"), http.StatusForbidden)
}
