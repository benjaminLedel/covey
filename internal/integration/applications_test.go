package integration

import (
	"context"
	"net/http"
	"slices"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// TestApplicationsAsOneList pins the applications routes (#792): the list says
// per draft whether it could work today and names what is missing; the batch
// hires the ready ones through the single route's path, refuses the others
// with their missing credentials, stays idempotent, rejects only drafts, and
// is closed to a role that may not hire.
func TestApplicationsAsOneList(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	s.mitglied(t, "auditor@test.local", "Auditor", "auditor", "auditor-passwort")
	auditor := login(t, s, "auditor@test.local", "auditor-passwort")

	draft := func(slug, access string) uuid.UUID {
		t.Helper()
		a, err := s.registry.CreateDraft(ctx, s.orgID, slug, strings.ToUpper(slug[:1])+slug[1:], "mock", &s.adminID)
		if err != nil {
			t.Fatal(err)
		}
		files := map[string]string{"SOUL.md": "# " + slug + "\n\n## Role\nWorks."}
		if access != "" {
			files["ACCESS.md"] = access
		}
		if _, err := s.registry.SaveConfig(ctx, a.ID, files, &s.adminID); err != nil {
			t.Fatal(err)
		}
		return a.ID
	}
	ready := draft("ready", "- system: zammad scope: read,write")
	unready := draft("unready", "- system: gitlab scope: read")
	plain := draft("plain", "")
	for _, k := range []string{"zammad_token", "zammad_url"} {
		if err := s.secrets.Put(ctx, s.orgID, k, "value-"+k); err != nil {
			t.Fatal(err)
		}
	}

	// Drafted by the People department in a task: the platform's own
	// lifecycle record says so, and the list passes it on.
	people := s.newSupportAgent("people")
	if _, err := s.pool.Exec(ctx, `INSERT INTO recording_events (org_id, agent_id, kind, payload)
		VALUES ($1, $2, 'lifecycle', jsonb_build_object('status', 'agent_drafted', 'drafted_agent', $3::text))`,
		s.orgID, people.ID, unready.String()); err != nil {
		t.Fatal(err)
	}

	list := admin.expectList(http.MethodGet, "/api/v1/applications", nil, http.StatusOK)
	byID := map[string]map[string]any{}
	for _, a := range list {
		byID[a["id"].(string)] = a
	}
	if len(byID) != 3 {
		t.Fatalf("three drafts, three applications: %v", list)
	}
	if r := byID[ready.String()]; r["ready"] != true || len(r["accesses"].([]any)) != 2 {
		t.Fatalf("zammad with its credentials stored is ready, beside the browser everybody has: %v", r)
	}
	u := byID[unready.String()]
	if u["ready"] != false || !slices.Contains(u["missing_secrets"].([]any), any("gitlab_token")) {
		t.Fatalf("gitlab without a token is not ready, and says what is missing: %v", u)
	}
	if strings.Contains(strings.Join(func() []string {
		var v []string
		for _, a := range list {
			v = append(v, a["slug"].(string))
		}
		return v
	}(), ","), "value-") {
		t.Fatal("no secret value may appear in the list")
	}
	if by, _ := u["drafted_by"].(map[string]any); by == nil || by["agent_name"] != people.DisplayName {
		t.Fatalf("the drafting agent is named: %v", u["drafted_by"])
	}
	if by, _ := byID[plain.String()]["drafted_by"].(map[string]any); by == nil || by["human_name"] != "Admin" {
		t.Fatalf("a draft made by a person names the person: %v", byID[plain.String()]["drafted_by"])
	}
	if byID[plain.String()]["ready"] != true {
		t.Fatalf("a draft without accesses needs nothing: %v", byID[plain.String()])
	}

	// The role check: an auditor reads the agents, it does not hire them.
	auditor.expect(http.MethodGet, "/api/v1/applications", nil, http.StatusForbidden)
	auditor.expect(http.MethodPost, "/api/v1/applications/hire", map[string]any{"ids": []string{ready.String()}}, http.StatusForbidden)
	auditor.expect(http.MethodPost, "/api/v1/applications/reject", map[string]any{"ids": []string{plain.String()}}, http.StatusForbidden)
	admin.expect(http.MethodPost, "/api/v1/applications/hire", map[string]any{"ids": []string{}}, http.StatusBadRequest)

	out := admin.expect(http.MethodPost, "/api/v1/applications/hire",
		map[string]any{"ids": []string{ready.String(), unready.String(), "no-uuid", uuid.NewString()}}, http.StatusOK)
	results := out["results"].([]any)
	if len(results) != 4 || out["hired"] != float64(1) || out["failed"] != float64(3) {
		t.Fatalf("one hired, three refused: %v", out)
	}
	r0, r1 := results[0].(map[string]any), results[1].(map[string]any)
	if r0["ok"] != true || r0["agent"].(map[string]any)["hired_at"] == nil {
		t.Fatalf("the ready draft is hired: %v", r0)
	}
	firstDay := r0["agent"].(map[string]any)["hired_at"]
	if r1["ok"] != false || !strings.Contains(r1["error"].(string), "gitlab_token") ||
		!slices.Contains(r1["missing_secrets"].([]any), any("gitlab_token")) {
		t.Fatalf("the unready draft is refused with its missing credentials: %v", r1)
	}
	if results[2].(map[string]any)["error"] != "invalid id" || results[3].(map[string]any)["error"] != "agent not found" {
		t.Fatalf("bad ids say why: %v", results[2:])
	}
	if got, _ := s.registry.Get(ctx, unready); !got.Draft() {
		t.Fatal("the refused draft stays a draft")
	}

	// Idempotent, as the single route: a second click, the first day kept.
	again := admin.expect(http.MethodPost, "/api/v1/applications/hire",
		map[string]any{"ids": []string{ready.String()}}, http.StatusOK)
	r := again["results"].([]any)[0].(map[string]any)
	if r["ok"] != true || r["agent"].(map[string]any)["hired_at"] != firstDay {
		t.Fatalf("hiring twice keeps the first day: %v → %v", firstDay, r)
	}

	// The hired one has left the list.
	for _, a := range admin.expectList(http.MethodGet, "/api/v1/applications", nil, http.StatusOK) {
		if a["id"] == ready.String() {
			t.Fatal("a hired agent is no application")
		}
	}

	// Rejecting: the web's Reject, for drafts only.
	rej := admin.expect(http.MethodPost, "/api/v1/applications/reject",
		map[string]any{"ids": []string{plain.String(), ready.String()}}, http.StatusOK)
	rr := rej["results"].([]any)
	if rr[0].(map[string]any)["ok"] != true || rr[1].(map[string]any)["ok"] != false {
		t.Fatalf("the draft goes, the colleague stays: %v", rej)
	}
	if _, err := s.registry.Get(ctx, plain); err == nil {
		t.Fatal("a rejected draft is deleted")
	}
	if _, err := s.registry.Get(ctx, ready); err != nil {
		t.Fatal("a hired colleague is not rejected by a batch")
	}

	// Each hire stands on the trail as the single route would have put it.
	var seen bool
	for _, e := range auditSpur(t, admin) {
		if e.Method == http.MethodPost && e.Path == "/api/v1/agents/"+ready.String()+"/hire" && e.Status == http.StatusOK {
			seen = true
		}
	}
	if !seen {
		t.Fatal("the batch's hires are missing from the audit trail")
	}
}
