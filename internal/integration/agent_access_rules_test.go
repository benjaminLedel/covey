package integration

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/observability"
)

// FR-004, the rules beyond seeing: who decides which approval, who opens a
// private agent wider, what happens to a private agent whose owner leaves,
// and the monthly budget per person.
func TestAgentAccessDecisionsAndOwnership(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	ownerID := s.mitglied(t, "own@test.local", "Owner", "member", "owner-passwort-1")
	workerID := s.mitglied(t, "work@test.local", "Worker", "member", "worker-passwort-1")
	s.mitglied(t, "sec@test.local", "Security", "security", "security-passwort")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	owner := login(t, s, "own@test.local", "owner-passwort-1")
	worker := login(t, s, "work@test.local", "worker-passwort-1")
	sec := login(t, s, "sec@test.local", "security-passwort")

	admin.expect(http.MethodPut, "/api/v1/org/access",
		map[string]any{"model": "scoped", "private_agents": "member"}, http.StatusOK)
	created := owner.expect(http.MethodPost, "/api/v1/agents",
		map[string]string{"slug": "own-helper", "display_name": "Helper", "runtime": "mock"}, http.StatusCreated)
	agentID := uuid.MustParse(created["id"].(string))
	base := "/api/v1/agents/" + agentID.String()
	owner.expect(http.MethodPut, base+"/access", map[string]any{"visibility": "private",
		"grants": []map[string]string{{"subject_kind": "human", "subject_id": workerID.String(), "level": "work"}}}, http.StatusOK)

	// Approvals: work decides a work gate, not a guard-rail gate.
	work, err := s.obs.CreateApproval(ctx, s.orgID, agentID, nil, "workflow:step", observability.OriginWork, map[string]any{})
	if err != nil {
		t.Fatal(err)
	}
	rail, err := s.obs.CreateApproval(ctx, s.orgID, agentID, nil, "http.post", observability.OriginGuardrail, map[string]any{})
	if err != nil {
		t.Fatal(err)
	}
	inbox := worker.expect(http.MethodGet, "/api/v1/inbox?type=approval", nil, http.StatusOK)
	decides := map[string]any{}
	for _, it := range inbox["items"].([]any) {
		e := it.(map[string]any)
		decides[e["id"].(string)] = e["can_decide"]
	}
	if decides[work.ID.String()] != true || decides[rail.ID.String()] != false {
		t.Fatalf("can_decide must follow the origin, got %v", decides)
	}
	worker.expect(http.MethodPost, "/api/v1/approvals/"+rail.ID.String()+"/decide", map[string]bool{"approve": true}, http.StatusForbidden)
	worker.expect(http.MethodPost, "/api/v1/approvals/"+work.ID.String()+"/decide", map[string]bool{"approve": true}, http.StatusOK)
	owner.expect(http.MethodPost, "/api/v1/approvals/"+rail.ID.String()+"/decide", map[string]bool{"approve": false}, http.StatusOK)
	rail2, _ := s.obs.CreateApproval(ctx, s.orgID, agentID, nil, "http.post", observability.OriginGuardrail, map[string]any{})
	sec.expect(http.MethodPost, "/api/v1/approvals/"+rail2.ID.String()+"/decide", map[string]bool{"approve": false}, http.StatusOK)

	// Sharing wider is the organisation's call, by default org_admin's.
	owner.expect(http.MethodPut, base+"/access", map[string]any{"visibility": "org"}, http.StatusForbidden)
	admin.expect(http.MethodPut, "/api/v1/org/access", map[string]string{"private_sharing": "owner"}, http.StatusOK)
	owner.expect(http.MethodPut, base+"/access", map[string]any{"visibility": "department"}, http.StatusOK)
	owner.expect(http.MethodPut, base+"/access", map[string]any{"visibility": "private"}, http.StatusOK)

	// Handing a private agent on makes the new owner keep it: the
	// organisation's limit counts for them.
	mine := worker.expect(http.MethodPost, "/api/v1/agents",
		map[string]string{"slug": "work-helper", "display_name": "Mine", "runtime": "mock"}, http.StatusCreated)
	worker.expect(http.MethodPut, "/api/v1/agents/"+mine["id"].(string)+"/access",
		map[string]any{"visibility": "private"}, http.StatusOK)
	admin.expect(http.MethodPut, "/api/v1/org/access", map[string]any{"private_agent_max": 1}, http.StatusOK)
	owner.expect(http.MethodPut, base+"/owner", map[string]string{"owner_id": workerID.String()}, http.StatusConflict)
	owner.expect(http.MethodPut, base+"/owner", map[string]string{"owner_id": uuid.NewString()}, http.StatusBadRequest)
	// Nobody takes an agent for themselves: without a grant the worker does
	// not even see it.
	worker.expect(http.MethodPut, base+"/owner", map[string]string{"owner_id": workerID.String()}, http.StatusNotFound)

	// The owner leaves: the private agent stops and waits, ownerless, for
	// org_admin to hand it on.
	admin.expect(http.MethodDelete, "/api/v1/users/"+ownerID.String(), nil, http.StatusOK)
	var killed bool
	var owned *uuid.UUID
	if err := s.pool.QueryRow(ctx, `SELECT killed, owner_id FROM agents WHERE id=$1`, agentID).Scan(&killed, &owned); err != nil {
		t.Fatal(err)
	}
	if !killed || owned != nil {
		t.Fatalf("a private agent without owner must stop and be ownerless: killed=%v owner=%v", killed, owned)
	}
	// org_admin sets the limit and is not held to it.
	admin.expect(http.MethodPut, base+"/owner", map[string]string{"owner_id": workerID.String()}, http.StatusOK)
	if got := worker.expect(http.MethodGet, base, nil, http.StatusOK); got["access"] != "own" {
		t.Fatalf("the new owner must own it, got %v", got["access"])
	}
	var told int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM notifications n JOIN accounts a ON a.id=n.account_id
		WHERE n.kind='owner_changed' AND a.email='work@test.local'`).Scan(&told); err != nil {
		t.Fatal(err)
	}
	if told != 1 {
		t.Fatalf("the new owner must hear of the handover once, got %d", told)
	}
}

// The monthly budget per person covers a person's private agents: used up,
// the agent pauses like at its own cap.
func TestPrivateAgentOwnerBudget(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("private-budget")
	var human uuid.UUID
	if err := s.pool.QueryRow(ctx, `SELECT id FROM humans WHERE org_id=$1 ORDER BY created_at LIMIT 1`, s.orgID).Scan(&human); err != nil {
		t.Fatal(err)
	}
	// The mock runtime reports 0.0123 USD per run; the person's budget is below that.
	if _, err := s.pool.Exec(ctx, `UPDATE agents SET visibility='private', owner_id=$2 WHERE id=$1`, agent.ID, human); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE organizations SET private_agent_budget_usd=0.01 WHERE id=$1`, s.orgID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Teuer", "", "manual", 3); err != nil {
		t.Fatal(err)
	}
	waitFor(t, "private agent paused by its owner's budget", 15*time.Second, func() bool {
		return s.agentStatus(agent.ID) == "killed"
	})
}
