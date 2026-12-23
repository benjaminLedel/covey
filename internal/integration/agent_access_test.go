package integration

import (
	"net/http"
	"testing"
)

// FR-004: access per agent. Under the open model everything stays as it was;
// the scoped model hides what a seat has no access to, grants open it, a
// member may keep private agents where the organisation lets them, and
// security reads a private agent only by break glass.
func TestAgentAccessScopedModel(t *testing.T) {
	s := newStack(t)
	m1ID := s.mitglied(t, "m1@test.local", "Member One", "member", "member-passwort-1")
	s.mitglied(t, "m2@test.local", "Member Two", "member", "member-passwort-2")
	s.mitglied(t, "owner@test.local", "Agent Owner", "agent_owner", "owner-passwort")
	s.mitglied(t, "sec@test.local", "Security", "security", "security-passwort")

	admin := login(t, s, "admin@test.local", "admin-passwort")
	m1 := login(t, s, "m1@test.local", "member-passwort-1")
	m2 := login(t, s, "m2@test.local", "member-passwort-2")
	sec := login(t, s, "sec@test.local", "security-passwort")

	created := admin.expect(http.MethodPost, "/api/v1/agents",
		map[string]string{"slug": "shared", "display_name": "Shared", "runtime": "mock"}, http.StatusCreated)
	agentID := created["id"].(string)
	base := "/api/v1/agents/" + agentID

	// Open: every seat sees every agent; a member cannot change it.
	if !listed(m1.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK), agentID) {
		t.Fatal("open model: a member must see every agent")
	}
	m1.expect(http.MethodPut, base+"/config", map[string]any{"files": map[string]string{"SOUL.md": "# x"}}, http.StatusForbidden)
	m1.expect(http.MethodPost, "/api/v1/agents", map[string]string{"slug": "mine", "display_name": "Mine"}, http.StatusForbidden)

	// The preview names who loses what: the agent_owner, who owns every agent
	// under the open model, keeps only view of an agent somebody else owns.
	preview := admin.expect(http.MethodGet, "/api/v1/org/access/preview", nil, http.StatusOK)
	if !hasChange(preview, "owner@test.local", agentID, "own", "view") {
		t.Fatalf("preview misses the agent_owner's loss: %v", preview)
	}
	m1.expect(http.MethodPut, "/api/v1/org/access", map[string]string{"model": "scoped"}, http.StatusForbidden)
	admin.expect(http.MethodPut, "/api/v1/org/access", map[string]string{"model": "scoped"}, http.StatusOK)

	// Scoped, the agent at org visibility: members view it, cannot give work.
	m1.expect(http.MethodGet, base+"/backlog", nil, http.StatusOK)
	m1.expect(http.MethodPost, base+"/tasks", map[string]any{"title": "x"}, http.StatusForbidden)

	// Private: gone for the members, 404 and not in the list.
	admin.expect(http.MethodPut, base+"/access", map[string]any{"visibility": "private"}, http.StatusOK)
	m1.expect(http.MethodGet, base, nil, http.StatusNotFound)
	if listed(m1.expectList(http.MethodGet, "/api/v1/agents", nil, http.StatusOK), agentID) {
		t.Fatal("scoped model: a private agent must not be listed for a stranger")
	}

	// A grant opens it at its level, for that person only.
	admin.expect(http.MethodPut, base+"/access", map[string]any{"visibility": "private",
		"grants": []map[string]string{{"subject_kind": "human", "subject_id": m1ID.String(), "level": "work"}}}, http.StatusOK)
	got := m1.expect(http.MethodGet, base, nil, http.StatusOK)
	if got["access"] != "work" {
		t.Fatalf("the grant must give work, got %v", got["access"])
	}
	m1.expect(http.MethodPost, base+"/tasks", map[string]any{"title": "Granted work", "body": "[mock:result ok]"}, http.StatusCreated)
	m1.expect(http.MethodPut, base+"/config", map[string]any{"files": map[string]string{"SOUL.md": "# x"}}, http.StatusForbidden)
	m1.expect(http.MethodPut, base+"/access", map[string]any{"visibility": "org"}, http.StatusForbidden)
	m2.expect(http.MethodGet, base, nil, http.StatusNotFound)

	// Private agents of a member, within the organisation's limit.
	admin.expect(http.MethodPut, "/api/v1/org/access",
		map[string]any{"private_agents": "member", "private_agent_max": 1}, http.StatusOK)
	own := m1.expect(http.MethodPost, "/api/v1/agents",
		map[string]string{"slug": "m1-assistant", "display_name": "Assistant", "runtime": "mock"}, http.StatusCreated)
	if own["visibility"] != "private" {
		t.Fatalf("a member's agent must start private, got %v", own["visibility"])
	}
	m1.expect(http.MethodPost, "/api/v1/agents",
		map[string]string{"slug": "m1-second", "display_name": "Second"}, http.StatusConflict)
	ownBase := "/api/v1/agents/" + own["id"].(string)
	m1.expect(http.MethodPut, ownBase+"/config", map[string]any{"files": map[string]string{"SOUL.md": "# mine"}}, http.StatusOK)

	// The organisation keeps metadata, not the work.
	meta := admin.expect(http.MethodGet, ownBase, nil, http.StatusOK)
	if meta["access"] != "meta" {
		t.Fatalf("org_admin must hold metadata of a private agent, got %v", meta["access"])
	}
	admin.expect(http.MethodGet, ownBase+"/backlog", nil, http.StatusForbidden)
	m2.expect(http.MethodGet, ownBase, nil, http.StatusNotFound)

	// The lists over every agent (#886) keep the same limits: the owner finds
	// the private agent's task and page, whoever holds metadata or less does
	// not, and an agent open to a seat stays in its list.
	m1.expect(http.MethodPost, ownBase+"/tasks", map[string]any{"title": "Private work"}, http.StatusCreated)
	m1.expect(http.MethodPost, ownBase+"/memories", map[string]string{"title": "Private page", "content": "Only 100% mine"}, http.StatusCreated)
	titled := func(c *apiClient, path, title string) bool {
		for _, x := range c.expectList(http.MethodGet, path, nil, http.StatusOK) {
			if x["title"] == title {
				return true
			}
		}
		return false
	}
	open, finished := "/api/v1/tasks", "/api/v1/tasks?state=finished"
	for name, c := range map[string]*apiClient{"org_admin": admin, "stranger": m2, "security": sec} {
		if titled(c, open, "Private work") || titled(c, finished, "Private work") || titled(c, "/api/v1/wiki/pages", "Private page") {
			t.Fatalf("%s must not find a private agent's work in the lists over every agent", name)
		}
	}
	if !titled(m1, open, "Private work") && !titled(m1, finished, "Private work") {
		t.Fatal("the owner must find the task in the list over every agent")
	}
	if !titled(m1, "/api/v1/wiki/pages?q=100%25", "Private page") || titled(m1, "/api/v1/wiki/pages?q=1%25mine", "Private page") {
		t.Fatal("the pages must be searched by their words, wildcards taken literally")
	}
	if !titled(admin, open, "Granted work") && !titled(admin, finished, "Granted work") {
		t.Fatal("an agent open to the seat must be in its list")
	}

	// Security: metadata, until it breaks the glass with a reason.
	sec.expect(http.MethodGet, ownBase+"/backlog", nil, http.StatusForbidden)
	sec.expect(http.MethodPost, ownBase+"/break-glass", map[string]string{"reason": " "}, http.StatusBadRequest)
	sec.expect(http.MethodPost, ownBase+"/break-glass", map[string]string{"reason": "incident 42"}, http.StatusCreated)
	sec.expect(http.MethodGet, ownBase+"/backlog", nil, http.StatusOK)
	m1.expect(http.MethodPost, ownBase+"/break-glass", map[string]string{"reason": "x"}, http.StatusForbidden)

	// Back to open: everything as before.
	admin.expect(http.MethodPut, "/api/v1/org/access", map[string]string{"model": "open"}, http.StatusOK)
	m2.expect(http.MethodGet, ownBase, nil, http.StatusOK)
}

func listed(list []map[string]any, id string) bool {
	for _, a := range list {
		if a["id"] == id {
			return true
		}
	}
	return false
}

func hasChange(preview map[string]any, email, agentID, from, to string) bool {
	changes, _ := preview["changes"].([]any)
	for _, c := range changes {
		m, _ := c.(map[string]any)
		if m["email"] == email && m["agent_id"] == agentID && m["from"] == from && m["to"] == to {
			return true
		}
	}
	return false
}
