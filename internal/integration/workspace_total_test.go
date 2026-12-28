package integration

import (
	"context"
	"net/http"
	"testing"

	"github.com/google/uuid"

	"covey/internal/org"
	"covey/internal/settings"
	"covey/internal/workspace"
)

// All workspaces on the standard limit share one amount (#1002): it stops each
// of them, not one with a limit of its own, and deleting an account does not
// give anything back.
func TestAllWorkspacesShareOneLimit(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	operator(t, s)
	open(t, s, "50")
	c, mine := enter(t, s, "admin@test.local", "admin-passwort")
	is := func(what string, open, full bool) {
		t.Helper()
		al, err := s.workspaces.Allowance(ctx, mine)
		if err != nil || al.Open() != open || al.Full != full {
			t.Fatalf("%s: open %v, full %v (%v)", what, al.Open(), al.Full, err)
		}
	}
	book := func(org uuid.UUID, usd float64) {
		t.Helper()
		if err := s.workspaces.Book(ctx, org, uuid.Nil, workspace.Usage{Model: "m", USD: usd}); err != nil {
			t.Fatal(err)
		}
	}

	book(mine, 6)
	is("no total is set", true, false)
	const key = "/api/v1/platform/settings/" + settings.PersonalTotal
	c.expect(http.MethodPut, key, map[string]string{"value": "-1"}, http.StatusBadRequest)
	c.expect(http.MethodPut, key, map[string]string{"value": "10"}, http.StatusOK)
	is("6 of 10", true, false)

	// Somebody else's consumption counts, also after the account is gone.
	other := uuid.New()
	if _, err := s.pool.Exec(ctx, `WITH a AS (INSERT INTO accounts (id,email,password_hash) VALUES ($1,'bo@example.org','x') RETURNING id)
		INSERT INTO organizations (id,name,personal_account_id) SELECT $1,'w',id FROM a`, other); err != nil {
		t.Fatal(err)
	}
	book(other, 4)
	is("10 of 10", false, true)
	if err := org.NewStore(s.pool).DeleteAccount(ctx, other); err != nil {
		t.Fatal(err)
	}
	is("after the other account was deleted", false, true)
	if got := c.expect(http.MethodGet, "/api/v1/me/workspace", nil, http.StatusOK); got["full"] != true || got["open"] != false {
		t.Fatalf("the person is told why: %v", got)
	}
	if got := c.expect(http.MethodGet, "/api/v1/platform/workspaces/total", nil, http.StatusOK); got["spent_usd"] != float64(10) || got["limit_usd"] != float64(10) {
		t.Fatalf("the operator reads the sum: %v", got)
	}

	// A limit of one's own takes the workspace out of the shared amount.
	own := 20.0
	if err := s.workspaces.SetLimit(ctx, mine, &own); err != nil {
		t.Fatal(err)
	}
	is("with a limit of its own", true, false)
	book(mine, 3)
	if total, err := s.workspaces.Total(ctx); err != nil || total.SpentUSD != 10 {
		t.Fatalf("counted towards the others: %v (%v)", total.SpentUSD, err)
	}

	// Empty takes the limit away again.
	if err := s.workspaces.SetLimit(ctx, mine, nil); err != nil {
		t.Fatal(err)
	}
	is("back on the standard limit", false, true)
	c.expect(http.MethodPut, key, map[string]string{"value": ""}, http.StatusOK)
	is("without a total", true, false)
}

// The sum is the operator's to know.
func TestTheTotalIsForTheOperator(t *testing.T) {
	s := newStack(t)
	c := login(t, s, "admin@test.local", "admin-passwort")
	if res := c.do(http.MethodGet, "/api/v1/platform/workspaces/total", nil); res.StatusCode < 400 {
		t.Fatalf("an organisation's administrator reads it: %d", res.StatusCode)
	}
}
