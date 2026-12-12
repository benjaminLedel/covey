// Package access answers one question: what may this seat do with this agent
// (FR-004)?
//
// An org role (identity.Role*) says what a seat may do across its
// organisation: guard rails, members, cost, the kill switch. It does not say
// which agents the seat works with. That is the level computed here, per
// seat and agent, from the agent's owner, its supervisor, its visibility, the
// grants on it, and a floor per org role.
//
// The organisation chooses whether the derivation applies: ModelOpen keeps
// the behaviour from before FR-004 (every seat sees every agent, org_admin
// and agent_owner own all of them), ModelScoped switches it on.
//
// Nothing outside this package computes access. Routes ask for a level
// (httpapi.agentAccess), lists filter through Store.Levels.
package access

import (
	"covey/internal/identity"

	"github.com/google/uuid"
)

// Level is what a seat may do with one agent. Levels are ordered.
type Level int

const (
	// None: the agent does not exist for this seat.
	None Level = iota
	// Meta: the agent appears in administrative views (name, owner, state,
	// cost, kill switch), without its work: no backlog, conversations, wiki,
	// results.
	Meta
	// View: see the agent and its work.
	View
	// Work: give it work — tasks, wake, messages, answers, work approvals.
	Work
	// Own: change it — configuration, secrets of a private agent, visibility
	// and grants, hiring, pausing, deleting. Read the recording.
	Own
)

func (l Level) String() string {
	switch l {
	case Meta:
		return "meta"
	case View:
		return "view"
	case Work:
		return "work"
	case Own:
		return "own"
	}
	return "none"
}

// ParseGrantLevel reads a level as stored in agent_grants and in
// agents.visibility_level. Anything unknown is None: a value nobody can read
// must not widen access.
func ParseGrantLevel(s string) Level {
	switch s {
	case "view":
		return View
	case "work":
		return Work
	case "own":
		return Own
	}
	return None
}

// Model is the organisation's switch.
type Model string

const (
	ModelOpen   Model = "open"
	ModelScoped Model = "scoped"
)

// Visibility of an agent.
type Visibility string

const (
	Private    Visibility = "private"
	Department Visibility = "department"
	Org        Visibility = "org"
)

// ValidVisibility reports whether v is one of the three.
func ValidVisibility(v string) bool {
	switch Visibility(v) {
	case Private, Department, Org:
		return true
	}
	return false
}

// Seat is what the computation needs to know about the person asking.
type Seat struct {
	ID          uuid.UUID
	Role        string
	Departments map[uuid.UUID]bool // the one they belong to and the ones they lead
}

// AgentFacts is what it needs to know about the agent.
type AgentFacts struct {
	ID              uuid.UUID
	OwnerID         *uuid.UUID
	SupervisorID    *uuid.UUID
	DepartmentID    *uuid.UUID
	Visibility      Visibility
	VisibilityLevel Level // View or Work
}

// Grant is one row of agent_grants.
type Grant struct {
	AgentID     uuid.UUID
	SubjectKind string // "human" | "department"
	SubjectID   uuid.UUID
	Level       Level
}

// Access is a seat's access to one agent.
type Access struct {
	Level Level
	// BreakGlass: security or an auditor opened the agent with a reason, for a
	// limited time. It raises the level to View and allows the recording.
	BreakGlass bool
}

// CanReadRecording: the recording shows screenshots and tool calls, the most
// sensitive thing covey stores about an agent. Under the open model it stays
// with everyone who sees the agent, as before.
func (a Access) CanReadRecording(m Model) bool {
	if m == ModelOpen {
		return a.Level >= View
	}
	return a.Level >= Own || a.BreakGlass
}

// Compute is the one place a level is decided. grants are the grants on this
// agent; breakGlass says whether the seat has an open break glass on it.
func Compute(m Model, s Seat, a AgentFacts, grants []Grant, breakGlass bool) Access {
	if m != ModelScoped {
		switch s.Role {
		case identity.RoleOrgAdmin, identity.RoleAgentOwner:
			return Access{Level: Own}
		}
		return Access{Level: View}
	}

	lvl := None
	raise := func(l Level) {
		if l > lvl {
			lvl = l
		}
	}
	if a.OwnerID != nil && *a.OwnerID == s.ID {
		raise(Own)
	}
	// The supervisor is who the agent escalates to: answering is giving work.
	if a.SupervisorID != nil && *a.SupervisorID == s.ID {
		raise(Work)
	}
	switch a.Visibility {
	case Org:
		raise(a.VisibilityLevel)
	case Department:
		if a.DepartmentID != nil && s.Departments[*a.DepartmentID] {
			raise(a.VisibilityLevel)
		}
	}
	for _, g := range grants {
		if g.AgentID != a.ID {
			continue
		}
		switch g.SubjectKind {
		case "human":
			if g.SubjectID == s.ID {
				raise(g.Level)
			}
		case "department":
			if s.Departments[g.SubjectID] {
				raise(g.Level)
			}
		}
	}
	// Floors of the org roles. An organisation needs to know what every agent
	// costs and be able to stop it; it does not need to read a private one.
	switch s.Role {
	case identity.RoleOrgAdmin:
		if a.Visibility == Private {
			raise(Meta)
		} else {
			raise(View)
		}
	case identity.RoleSecurity, identity.RoleAuditor, identity.RoleControlling:
		raise(Meta)
	}
	if breakGlass {
		raise(View)
	}
	return Access{Level: lvl, BreakGlass: breakGlass}
}
