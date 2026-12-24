package integration

import (
	"net/http"
	"testing"

	"github.com/google/uuid"
)

// One account in two organisations (#262): the operator hands out the seat, the
// person switches, and every answer follows the active seat.
func TestAccountInTwoOrganisations(t *testing.T) {
	s := newStack(t)
	s.alsSystemadmin(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")

	created := admin.expect(http.MethodPost, "/api/v1/platform/orgs", map[string]string{
		"name": "Second Org", "admin_email": "chef@second.local", "admin_name": "Chef",
		"admin_password": "chef-passwort",
	}, http.StatusCreated)
	first, second := s.orgID.String(), created["id"].(string)
	s.mitglied(t, "anna@test.local", "Anna", "agent_owner", "anna-passwort")

	ids := map[string]string{}
	for _, a := range admin.expectList(http.MethodGet, "/api/v1/platform/accounts", nil, http.StatusOK) {
		ids[a["email"].(string)] = a["id"].(string)
	}
	anna, chef := ids["anna@test.local"], ids["chef@second.local"]
	if anna == "" || chef == "" {
		t.Fatalf("accounts missing from the list: %v", ids)
	}

	members := "/api/v1/platform/orgs/" + second + "/members"
	admin.expect(http.MethodPost, members, map[string]string{"account_id": anna, "role": "boss"}, http.StatusBadRequest)
	admin.expect(http.MethodPost, members, map[string]string{"account_id": uuid.NewString(), "role": "org_admin"}, http.StatusNotFound)
	admin.expect(http.MethodPost, "/api/v1/platform/orgs/"+uuid.NewString()+"/members",
		map[string]string{"account_id": anna, "role": "org_admin"}, http.StatusNotFound)
	admin.expect(http.MethodPost, members, map[string]string{"account_id": anna, "role": "org_admin"}, http.StatusCreated)
	admin.expect(http.MethodPost, members, map[string]string{"account_id": anna, "role": "auditor"}, http.StatusConflict)

	// Handing out seats is the instance's business: the second organisation's
	// own admin does not reach it.
	chefClient := login(t, s, "chef@second.local", "chef-passwort")
	chefClient.expect(http.MethodPost, members, map[string]string{"account_id": chef, "role": "org_admin"}, http.StatusNotFound)

	annaClient := login(t, s, "anna@test.local", "anna-passwort")
	if seats := annaClient.expectList(http.MethodGet, "/api/v1/auth/memberships", nil, http.StatusOK); len(seats) != 3 || seats[2]["personal"] != true {
		t.Fatalf("%d memberships, expected both organisations and the workspace: %v", len(seats), seats)
	}
	// Sign-in starts in the older seat, where she is agent_owner.
	if me := annaClient.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK); me["OrgID"] != first {
		t.Fatalf("signed in to %v, expected the first organisation", me["OrgID"])
	}
	annaClient.expect(http.MethodGet, "/api/v1/users", nil, http.StatusForbidden)

	// An organisation without her seat is no destination.
	annaClient.expect(http.MethodPost, "/api/v1/auth/switch-org", map[string]string{"org_id": uuid.NewString()}, http.StatusNotFound)

	switched := annaClient.expect(http.MethodPost, "/api/v1/auth/switch-org", map[string]string{"org_id": second}, http.StatusOK)
	if switched["OrgID"] != second || switched["Role"] != "org_admin" {
		t.Fatalf("after the switch: org %v, role %v", switched["OrgID"], switched["Role"])
	}
	users := annaClient.expectList(http.MethodGet, "/api/v1/users", nil, http.StatusOK)
	if len(users) != 2 {
		t.Fatalf("%d users in the second organisation, expected chef and anna: %v", len(users), users)
	}
	for _, u := range users {
		if u["org_id"] != second {
			t.Errorf("a user of another organisation: %v", u)
		}
	}

	// The role of the seat changes under a running session.
	admin.expect(http.MethodPatch, members+"/"+anna, map[string]string{"role": "auditor"}, http.StatusOK)
	if me := annaClient.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK); me["Role"] != "auditor" {
		t.Errorf("role after the change = %v, expected auditor", me["Role"])
	}
	// chef is now the second organisation's only admin.
	admin.expect(http.MethodDelete, members+"/"+chef, nil, http.StatusConflict)

	// Removing the seat she works from moves her session back to the first
	// organisation instead of signing her out of both.
	admin.expect(http.MethodDelete, members+"/"+anna, nil, http.StatusOK)
	if me := annaClient.expect(http.MethodGet, "/api/v1/auth/me", nil, http.StatusOK); me["OrgID"] != first {
		t.Fatalf("after removal the session is in %v, expected the first organisation", me["OrgID"])
	}
	admin.expect(http.MethodDelete, members+"/"+anna, nil, http.StatusNotFound)
}

// An organisation can start without an admin (#666): the operator creates the
// tenant and seats an existing account in it afterwards. Half an admin is
// still refused.
func TestOrganisationWithoutAdmin(t *testing.T) {
	s := newStack(t)
	s.alsSystemadmin(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")

	admin.expect(http.MethodPost, "/api/v1/platform/orgs", map[string]string{
		"name": "Half", "admin_email": "ada@example.org",
	}, http.StatusBadRequest)
	admin.expect(http.MethodPost, "/api/v1/platform/orgs", map[string]string{
		"name": "Half", "admin_password": "lang-genug",
	}, http.StatusBadRequest)

	created := admin.expect(http.MethodPost, "/api/v1/platform/orgs", map[string]string{"name": "Empty"}, http.StatusCreated)
	if n := created["human_count"].(float64); n != 0 {
		t.Fatalf("human_count %v, expected 0", n)
	}
	for _, o := range admin.expectList(http.MethodGet, "/api/v1/platform/orgs", nil, http.StatusOK) {
		if o["id"] == created["id"] && o["human_count"].(float64) != 0 {
			t.Fatalf("listed with %v humans, expected 0", o["human_count"])
		}
	}

	s.mitglied(t, "anna@test.local", "Anna", "agent_owner", "anna-passwort")
	var anna string
	for _, a := range admin.expectList(http.MethodGet, "/api/v1/platform/accounts", nil, http.StatusOK) {
		if a["email"] == "anna@test.local" {
			anna = a["id"].(string)
		}
	}
	admin.expect(http.MethodPost, "/api/v1/platform/orgs/"+created["id"].(string)+"/members",
		map[string]string{"account_id": anna, "role": "org_admin"}, http.StatusCreated)

	annaClient := login(t, s, "anna@test.local", "anna-passwort")
	switched := annaClient.expect(http.MethodPost, "/api/v1/auth/switch-org",
		map[string]string{"org_id": created["id"].(string)}, http.StatusOK)
	if switched["Role"] != "org_admin" {
		t.Fatalf("role %v after the switch, expected org_admin", switched["Role"])
	}
}

// An organisation's admin can add a person who already has a login elsewhere —
// that is what multi-organisation membership rests on — but the seat gives no
// power over the login itself (#688): the password of a login that works in
// another organisation, or holds a platform role, is its owner's to change.
func TestAdminCannotSetPasswordOfSharedLogin(t *testing.T) {
	s := newStack(t)
	s.alsSystemadmin(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPost, "/api/v1/platform/orgs", map[string]string{
		"name": "Second Org", "admin_email": "chef@second.local", "admin_name": "Chef",
		"admin_password": "chef-passwort",
	}, http.StatusCreated)
	chef := login(t, s, "chef@second.local", "chef-passwort")

	// The instance's system admin, added by address to the second organisation.
	seat := chef.expect(http.MethodPost, "/api/v1/users", map[string]string{
		"email": "admin@test.local", "display_name": "Admin", "role": "auditor", "password": "ignored-1",
	}, http.StatusCreated)
	chef.expect(http.MethodPatch, "/api/v1/users/"+seat["id"].(string),
		map[string]string{"password": "taken-over"}, http.StatusConflict)
	login(t, s, "admin@test.local", "admin-passwort")

	// The same for a login that is only shared, without any platform role.
	s.mitglied(t, "anna@test.local", "Anna", "agent_owner", "anna-passwort")
	annaSeat := chef.expect(http.MethodPost, "/api/v1/users", map[string]string{
		"email": "anna@test.local", "display_name": "Anna", "role": "auditor", "password": "ignored-1",
	}, http.StatusCreated)
	chef.expect(http.MethodPatch, "/api/v1/users/"+annaSeat["id"].(string),
		map[string]string{"password": "taken-over"}, http.StatusConflict)
	login(t, s, "anna@test.local", "anna-passwort")

	// A login that exists for this organisation alone stays the admin's to reset.
	own := chef.expect(http.MethodPost, "/api/v1/users", map[string]string{
		"email": "bert@second.local", "display_name": "Bert", "role": "auditor", "password": "bert-passwort",
	}, http.StatusCreated)
	chef.expect(http.MethodPatch, "/api/v1/users/"+own["id"].(string),
		map[string]string{"password": "neues-passwort"}, http.StatusOK)
	login(t, s, "bert@second.local", "neues-passwort")
}
