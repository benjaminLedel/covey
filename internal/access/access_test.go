package access

import (
	"testing"

	"covey/internal/identity"

	"github.com/google/uuid"
)

func TestOpenModelKeepsTheOldRules(t *testing.T) {
	a := AgentFacts{ID: uuid.New(), Visibility: Private}
	for role, want := range map[string]Level{
		identity.RoleOrgAdmin: Own, identity.RoleAgentOwner: Own,
		identity.RoleSecurity: View, identity.RoleAuditor: View, identity.RoleControlling: View, "member": View,
	} {
		if got := Compute(ModelOpen, Seat{ID: uuid.New(), Role: role}, a, nil, false).Level; got != want {
			t.Errorf("open, %s: %v, want %v", role, got, want)
		}
	}
}

func TestScopedLevels(t *testing.T) {
	me, owner, sup := uuid.New(), uuid.New(), uuid.New()
	sales, support := uuid.New(), uuid.New()
	agent := func(vis Visibility, lvl Level) AgentFacts {
		return AgentFacts{ID: uuid.New(), OwnerID: &owner, SupervisorID: &sup, DepartmentID: &sales,
			Visibility: vis, VisibilityLevel: lvl}
	}
	seat := func(id uuid.UUID, role string, deps ...uuid.UUID) Seat {
		s := Seat{ID: id, Role: role, Departments: map[uuid.UUID]bool{}}
		for _, d := range deps {
			s.Departments[d] = true
		}
		return s
	}
	member := "member"
	cases := []struct {
		name   string
		seat   Seat
		agent  AgentFacts
		grants func(AgentFacts) []Grant
		bg     bool
		want   Level
	}{
		{"owner owns a private agent", seat(owner, member), agent(Private, View), nil, false, Own},
		{"supervisor may give work", seat(sup, member), agent(Private, View), nil, false, Work},
		{"stranger sees nothing of a private agent", seat(me, member), agent(Private, Work), nil, false, None},
		{"department colleague gets the department level", seat(me, member, sales), agent(Department, Work), nil, false, Work},
		{"other department sees nothing", seat(me, member, support), agent(Department, Work), nil, false, None},
		{"org visibility at view", seat(me, member), agent(Org, View), nil, false, View},
		{"grant to the person", seat(me, member), agent(Private, View),
			func(a AgentFacts) []Grant { return []Grant{{a.ID, "human", me, Work}} }, false, Work},
		{"grant to the department", seat(me, member, support), agent(Private, View),
			func(a AgentFacts) []Grant { return []Grant{{a.ID, "department", support, View}} }, false, View},
		{"grant on another agent counts for nothing", seat(me, member), agent(Private, View),
			func(AgentFacts) []Grant { return []Grant{{uuid.New(), "human", me, Own}} }, false, None},
		{"org admin: metadata of a private agent", seat(me, identity.RoleOrgAdmin), agent(Private, View), nil, false, Meta},
		{"org admin: views a shared agent", seat(me, identity.RoleOrgAdmin), agent(Department, Work), nil, false, View},
		{"agent_owner role alone grants nothing", seat(me, identity.RoleAgentOwner), agent(Private, View), nil, false, None},
		{"controlling: metadata", seat(me, identity.RoleControlling), agent(Private, View), nil, false, Meta},
		{"security with break glass views", seat(me, identity.RoleSecurity), agent(Private, View), nil, true, View},
		{"the highest source wins", seat(owner, member, sales), agent(Department, View),
			func(a AgentFacts) []Grant { return []Grant{{a.ID, "human", owner, View}} }, false, Own},
	}
	for _, c := range cases {
		var gs []Grant
		if c.grants != nil {
			gs = c.grants(c.agent)
		}
		if got := Compute(ModelScoped, c.seat, c.agent, gs, c.bg).Level; got != c.want {
			t.Errorf("%s: %v, want %v", c.name, got, c.want)
		}
	}
}

func TestRecording(t *testing.T) {
	if !(Access{Level: View}).CanReadRecording(ModelOpen) {
		t.Error("open: whoever sees the agent reads its recording, as before")
	}
	if (Access{Level: Work}).CanReadRecording(ModelScoped) {
		t.Error("scoped: work is not enough for the recording")
	}
	if !(Access{Level: View, BreakGlass: true}).CanReadRecording(ModelScoped) {
		t.Error("scoped: break glass opens the recording")
	}
}
