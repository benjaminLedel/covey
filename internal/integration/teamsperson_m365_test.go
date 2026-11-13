package integration

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"covey/internal/agents"
	"covey/internal/orchestrator"
	"covey/internal/teamsuser"
	"covey/internal/teamsuser/usersys"
)

// Microsoft 365 as the person who wrote (#737): an agent that acts as the
// person gets the writer's token and mailbox for the m365 plugin — Ada's
// task works in Ada's mailbox, Bo's next one in Bo's, in the same sandbox —
// and a run no Teams message started never gets either.
func TestTeamsAgentUsesTheWritersMicrosoft365(t *testing.T) {
	usersys.Register()
	entra := newFakeEntra(t)
	var people *teamsuser.Service
	ts := newTeamsAppStackWith(t, func(ts *teamsAppStack, s *stack, m map[string]orchestrator.PlatformSystem) {
		people = teamsuser.New(s.pool, ts.box, ts.svc, nil)
		people.GraphBase = entra.srv.URL + "/v1.0"
		m[usersys.Name] = people
	})
	ts.svc.LoginBase = entra.srv.URL
	ts.svc.People = people
	ts.svc.ActsAsPerson = func(ctx context.Context, a agents.Agent) bool {
		ok, _ := ts.registry.HasAccess(ctx, a.ID, usersys.Name, "")
		return ok
	}
	ts.srv.TeamsUser = people
	ctx := context.Background()
	org := ts.org(ts.orgID, "tenant-a")
	entra.app = ts.bots[org].AppID
	for _, sys := range []string{usersys.Name, "m365"} {
		if err := ts.targets.SetEnabled(ctx, org, sys, true); err != nil {
			t.Fatal(err)
		}
	}
	vera, _ := ts.registry.Create(ctx, org, "vera", "Vera", "mock", nil)
	if _, err := ts.registry.SaveConfig(ctx, vera.ID, map[string]string{
		"SOUL.md":   "# Vera\n\n## Role\nAssist.",
		"ACCESS.md": "- system: teamsapp scope: read,write\n- system: teamsuser scope: read,write\n- system: m365 scope: read,write",
	}, nil); err != nil {
		t.Fatal(err)
	}

	msg := func(id, oid, text string) map[string]any {
		a := ts.message(id, "tenant-a", "19:group", text, nil)
		a["conversation"] = map[string]any{"id": "19:group", "conversationType": "groupChat", "tenantId": "tenant-a"}
		a["from"] = map[string]any{"id": "29:" + oid, "name": oid, "aadObjectId": oid}
		return a
	}
	exchange := func(oid, token string) {
		a := map[string]any{"type": "invoke", "name": "signin/tokenExchange", "id": "inv-" + oid, "serviceUrl": ts.conn.srv.URL,
			"from":         map[string]any{"id": "29:" + oid, "aadObjectId": oid},
			"recipient":    map[string]any{"id": "28:app"},
			"conversation": map[string]any{"id": "19:group", "tenantId": "tenant-a"},
			"value":        map[string]any{"id": "x", "connectionName": "covey", "token": token}}
		body, _ := json.Marshal(a)
		b := ts.bots[org]
		req, _ := http.NewRequest(http.MethodPost, ts.http.URL+"/api/webhooks/teamsapp/"+b.ID.String(), bytes.NewReader(body))
		req.Header.Set("Authorization", "Bearer valid-"+b.AppID)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("exchange for %s: %d", oid, resp.StatusCode)
		}
	}
	listMail := `Vera, [mock:action m365/list_mail {"limit":5}]` + "\n[mock:result Done]"
	reached := func(token, mailbox string) bool {
		return entra.sent(token, "/v1.0/users/"+mailbox+"/")
	}

	// Ada writes and signs in: her task reads her own mailbox, with her token.
	if _, out := ts.deliver(org, msg("a1", "oid-ada", listMail), "valid"); !strings.Contains(out, "sign_in_requested") {
		t.Fatalf("expected a sign-in request, got %s", out)
	}
	exchange("oid-ada", "sso-ada")
	waitFor(t, "Ada's mailbox read with Ada's token", 20*time.Second, func() bool {
		return reached("ada-access", "ada-access@example.org")
	})

	// Bo next, in the same sandbox: his own mailbox, never Ada's token.
	if _, out := ts.deliver(org, msg("b1", "oid-bo", listMail), "valid"); !strings.Contains(out, "sign_in_requested") {
		t.Fatalf("Bo: %s", out)
	}
	exchange("oid-bo", "sso-bo")
	waitFor(t, "Bo's mailbox read with Bo's token", 20*time.Second, func() bool {
		return reached("bo-access", "bo-access@example.org")
	})
	if reached("ada-access", "bo-access@example.org") || reached("bo-access", "ada-access@example.org") {
		t.Fatal("one writer's token reached the other's mailbox")
	}

	// A heartbeat: no person's token, and without m365 secrets of its own
	// the agent gets none at all.
	before := entra.count()
	task, err := ts.backlog.Create(ctx, org, vera.ID, "heartbeat", listMail, "heartbeat", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "the heartbeat run ends", 20*time.Second, func() bool {
		st := ts.taskState(task.ID)
		return st == "done" || st == "failed"
	})
	if entra.count() != before {
		t.Fatal("a run without a Teams writer reached Microsoft 365 with a person's token")
	}
}
