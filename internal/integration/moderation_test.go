package integration

import (
	"context"
	"net/http"
	"strings"
	"testing"
	"time"

	"covey/internal/chat"
	"covey/internal/push"
)

// A message is reported by who can read it, and the administrators of the
// organisation deal with it (#1033).
func TestReportingAMessage(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := teamLogin(t, s)
	adaID := s.mitglied(t, "ada@test.local", "Ada", "agent_owner", "ada-passwort")
	ada := login(t, s, "ada@test.local", "ada-passwort")
	s.mitglied(t, "eve@test.local", "Eve", "agent_owner", "eve-passwort")
	eve := login(t, s, "eve@test.local", "eve-passwort")
	agent := s.newSupportAgent("runa")
	conv := direkt(t, s, adaID, agent.ID)
	m, err := sagt(ctx, chat.New(s.pool), conv, chat.Agent(agent.ID), "Something rude")
	if err != nil {
		t.Fatal(err)
	}
	own, err := sagt(ctx, chat.New(s.pool), conv, chat.Human(adaID), "Mine")
	if err != nil {
		t.Fatal(err)
	}

	// The per-agent thread names the message a report is about.
	thread := ada.expect(http.MethodGet, "/api/v1/agents/"+agent.ID.String()+"/thread", nil, http.StatusOK)
	if got := thread["entries"].([]any)[0].(map[string]any)["message_id"]; got != m.ID.String() {
		t.Fatalf("thread entry names message %v, want %s", got, m.ID)
	}

	path := "/api/v1/conversations/" + conv.String() + "/messages/"
	rude := map[string]any{"reason": "offensive", "note": "Please look"}
	if r := eve.do(http.MethodPost, path+m.ID.String()+"/report", rude); r.StatusCode < 400 {
		t.Fatalf("somebody outside the conversation reported a message in it: %d", r.StatusCode)
	}
	ada.expect(http.MethodPost, path+m.ID.String()+"/report", map[string]any{"reason": "boring"}, http.StatusBadRequest)
	ada.expect(http.MethodPost, path+own.ID.String()+"/report", rude, http.StatusBadRequest)
	ada.expect(http.MethodPost, path+m.ID.String()+"/report", rude, http.StatusCreated)
	// Once more is the same report, with the later reason.
	ada.expect(http.MethodPost, path+m.ID.String()+"/report", map[string]any{"reason": "dangerous"}, http.StatusCreated)

	var mails int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM notifications WHERE kind='content_report'`).Scan(&mails); err != nil || mails != 1 {
		t.Fatalf("%d notices for one report (%v)", mails, err)
	}

	ada.expect(http.MethodGet, "/api/v1/reports", nil, http.StatusForbidden)
	list := admin.expectList(http.MethodGet, "/api/v1/reports", nil, http.StatusOK)
	if len(list) != 1 || list[0]["text"] != "Something rude" || list[0]["reason"] != "dangerous" ||
		list[0]["author_name"] != agent.DisplayName || list[0]["reporter_name"] != "Ada" || list[0]["status"] != "pending" {
		t.Fatalf("reports: %v", list)
	}
	id := list[0]["id"].(string)
	// The report outlives the conversation.
	if _, err := s.pool.Exec(ctx, `DELETE FROM conversations WHERE id=$1`, conv); err != nil {
		t.Fatal(err)
	}
	if r := admin.do(http.MethodPost, "/api/v1/reports/"+id+"/resolve", nil); r.StatusCode != http.StatusNoContent {
		t.Fatalf("resolve: %d", r.StatusCode)
	}
	if list = admin.expectList(http.MethodGet, "/api/v1/reports", nil, http.StatusOK); len(list) != 1 || list[0]["status"] != "resolved" {
		t.Fatalf("after resolving: %v", list)
	}
	// An organisation's report is not the operators' to see or to close.
	s.alsSystemadmin(t)
	op := teamLogin(t, s)
	if got := op.expectList(http.MethodGet, "/api/v1/platform/reports", nil, http.StatusOK); len(got) != 0 {
		t.Fatalf("the operators see an organisation's reports: %v", got)
	}
	op.expect(http.MethodPost, "/api/v1/platform/reports/"+id+"/resolve", nil, http.StatusNotFound)

	// Out of a personal workspace it is theirs, and the notice names nobody.
	if _, err := s.pool.Exec(ctx, `UPDATE organizations SET personal_account_id=NULL WHERE personal_account_id=(SELECT account_id FROM humans WHERE id=$1)`, adaID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE organizations SET personal_account_id=(SELECT account_id FROM humans WHERE id=$1) WHERE id=$2`, adaID, s.orgID); err != nil {
		t.Fatal(err)
	}
	if got, err := chat.New(s.pool).WorkspaceReports(ctx); err != nil || len(got) != 1 {
		t.Fatalf("reports of personal workspaces: %v (%v)", got, err)
	}
}

// One person blocks another: neither writes to the other directly, a shared
// group hides what the blocked one says, and nothing of it notifies (#1033).
func TestBlockingAPerson(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := teamLogin(t, s)
	adaID := s.mitglied(t, "ada@test.local", "Ada", "agent_owner", "ada-passwort")
	ada := login(t, s, "ada@test.local", "ada-passwort")
	bobID := s.mitglied(t, "bob@test.local", "Bob", "agent_owner", "bob-passwort")
	bob := login(t, s, "bob@test.local", "bob-passwort")
	with := func(id any) map[string]any {
		return map[string]any{"kind": "direct", "member": map[string]any{"kind": "human", "id": id}}
	}
	direct := ada.expect(http.MethodPost, "/api/v1/conversations", with(bobID), http.StatusCreated)["id"].(string)
	group := admin.expect(http.MethodPost, "/api/v1/conversations", map[string]any{"kind": "group", "title": "Lunch",
		"members": []any{map[string]any{"kind": "human", "id": adaID}, map[string]any{"kind": "human", "id": bobID}}}, http.StatusCreated)["id"].(string)
	for tok, c := range map[string]*apiClient{"tok-ada": ada, "tok-admin": admin} {
		c.expect(http.MethodPost, "/api/v1/me/push/devices", map[string]any{
			"token": tok, "platform": "android", "environment": "production", "lang": "en"}, http.StatusNoContent)
	}
	sender := &fakeSender{gone: map[string]bool{}}
	n := &push.Notifier{Pool: s.pool, Sender: sender, Lag: time.Millisecond}
	if _, err := n.Round(ctx); err != nil {
		t.Fatal(err)
	}

	if r := ada.do(http.MethodPut, "/api/v1/blocks/"+bobID.String(), nil); r.StatusCode != http.StatusNoContent {
		t.Fatalf("block: %d", r.StatusCode)
	}
	if got := ada.expect(http.MethodGet, "/api/v1/blocks", nil, http.StatusOK)["blocked"].([]any); len(got) != 1 || got[0] != bobID.String() {
		t.Fatalf("blocked: %v", got)
	}
	ada.expect(http.MethodPut, "/api/v1/blocks/"+adaID.String(), nil, http.StatusBadRequest)

	hello := map[string]any{"text": "Hello"}
	ada.expect(http.MethodPost, "/api/v1/conversations/"+direct+"/messages", hello, http.StatusForbidden)
	bob.expect(http.MethodPost, "/api/v1/conversations/"+direct+"/messages", hello, http.StatusForbidden)
	bob.expect(http.MethodPost, "/api/v1/conversations", with(adaID), http.StatusForbidden)
	bob.expect(http.MethodPost, "/api/v1/conversations", map[string]any{"kind": "group", "title": "Again",
		"members": []any{map[string]any{"kind": "human", "id": adaID}}}, http.StatusForbidden)

	bob.expect(http.MethodPost, "/api/v1/conversations/"+group+"/messages", hello, http.StatusCreated)
	seen := func(c *apiClient) map[string]any {
		msgs := c.expect(http.MethodGet, "/api/v1/conversations/"+group+"/messages", nil, http.StatusOK)["messages"].([]any)
		return msgs[len(msgs)-1].(map[string]any)
	}
	if m := seen(ada); m["blocked"] != true || m["text"] != "" {
		t.Fatalf("Ada still reads the blocked person: %v", m)
	}
	if m := seen(admin); m["blocked"] != nil || m["text"] != "Hello" {
		t.Fatalf("somebody else lost the message: %v", m)
	}
	for _, c := range ada.expect(http.MethodGet, "/api/v1/conversations", nil, http.StatusOK)["conversations"].([]any) {
		c := c.(map[string]any)
		if last, _ := c["last"].(map[string]any); c["unread"] != float64(0) || (last != nil && last["text"] != "") {
			t.Fatalf("the list shows the blocked person's line: %v", c)
		}
	}
	time.Sleep(20 * time.Millisecond)
	if _, err := n.Round(ctx); err != nil {
		t.Fatal(err)
	}
	to := map[string]bool{}
	for _, m := range sender.take() {
		to[m.Token] = true
	}
	if to["tok-ada"] || !to["tok-admin"] {
		t.Fatalf("pushed to %v, want the administrator alone", to)
	}

	if r := ada.do(http.MethodDelete, "/api/v1/blocks/"+bobID.String(), nil); r.StatusCode != http.StatusNoContent {
		t.Fatalf("unblock: %d", r.StatusCode)
	}
	bob.expect(http.MethodPost, "/api/v1/conversations/"+direct+"/messages", hello, http.StatusCreated)
	if m := seen(ada); m["blocked"] != nil || !strings.Contains(m["text"].(string), "Hello") {
		t.Fatalf("after unblocking: %v", m)
	}
}
