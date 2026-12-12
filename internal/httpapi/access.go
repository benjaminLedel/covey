package httpapi

import (
	"context"
	"net/http"
	"slices"

	"covey/internal/access"
	"covey/internal/agents"
	"covey/internal/identity"
	"covey/internal/observability"
	"covey/internal/org"

	"github.com/google/uuid"
)

/* Access per agent (FR-004).

   A route on one agent states what it needs as an accessRule, and agentAccess
   is the only way such a route reaches its handler. The rule sees the seat's
   access to the agent (internal/access, the one place it is computed), the
   organisation's model and the principal.

   Two answers, as for a foreign agent before: below Meta the agent does not
   exist for this seat (404), above it the seat may know of it but not do this
   (403). */

// accessRule says whether a request may pass.
type accessRule struct {
	// need is the level the seat must have on the agent.
	need access.Level
	// orRoles may pass with roleFloor instead: functions that cut across all
	// agents (security on egress, the kill switch) and do not follow from a
	// relation to the agent.
	orRoles   []string
	roleFloor access.Level
	// recording: the route shows the recording (access.CanReadRecording).
	recording bool
	// ownPrivate: the owner of a private agent passes as well — the secrets
	// of one's own private agent are one's own business.
	ownPrivate bool
}

func (rule accessRule) allows(acc access.Access, m access.Model, p identity.Principal, a agents.Agent) bool {
	if rule.recording && !acc.CanReadRecording(m) {
		return false
	}
	if acc.Level >= rule.need {
		return true
	}
	if len(rule.orRoles) > 0 && slices.Contains(rule.orRoles, p.Role) && acc.Level >= rule.roleFloor {
		return true
	}
	if rule.ownPrivate && m == access.ModelScoped && acc.Level >= access.Own && a.Visibility == string(access.Private) {
		return true
	}
	return false
}

func level(l access.Level) accessRule { return accessRule{need: l} }

// levelOr: level l, or one of roles with at least floor.
func levelOr(l access.Level, roles []string, floor access.Level) accessRule {
	return accessRule{need: l, orRoles: roles, roleFloor: floor}
}

// rolesOnly: a cross-cutting function of the roles, on any agent the seat may
// know of. ownPrivate lets the owner of a private agent through as well.
func rolesOnly(roles []string, ownPrivate bool) accessRule {
	return accessRule{need: access.Own + 1, orRoles: roles, roleFloor: access.Meta, ownPrivate: ownPrivate}
}

func recordingRule() accessRule { return accessRule{need: access.View, recording: true} }

// accessKey carries the computed access through the context.
const accessKey ctxKey = "agent-access"

type agentAccessCtx struct {
	acc   access.Access
	model access.Model
}

// accessFrom is the access agentAccess computed for this request.
func accessFrom(r *http.Request) (access.Access, access.Model) {
	v, _ := r.Context().Value(accessKey).(agentAccessCtx)
	return v.acc, v.model
}

func (s *Server) accessStore() *access.Store {
	if s.Access == nil {
		s.Access = access.NewStore(s.Pool)
	}
	return s.Access
}

// agentAccess guards a route on one agent: the agent must belong to the
// principal's organisation, and the rule must allow the request. roles is
// the org-role gate in front (every seat, unless a route narrows it).
func (s *Server) agentAccess(roles []string, rule accessRule, next http.HandlerFunc) http.Handler {
	return s.rbac(roles, func(w http.ResponseWriter, r *http.Request) {
		id, err := uuid.Parse(r.PathValue("id"))
		if err != nil {
			writeErr(w, http.StatusBadRequest, "invalid id")
			return
		}
		p := principalFrom(r)
		agent, err := s.Registry.Get(r.Context(), id)
		// Foreign or non-existent is the same answer: whether an agent with
		// this id exists somewhere is no other organization's business.
		if err != nil || agent.OrgID != p.OrgID {
			writeErr(w, http.StatusNotFound, "agent not found")
			return
		}
		acc, m, err := s.accessStore().For(r.Context(), p.OrgID, p.ID, p.Role, agent.ID)
		if err != nil {
			writeErr(w, http.StatusInternalServerError, "access cannot be checked")
			return
		}
		// Below Meta the agent does not exist for this seat, as a foreign one.
		if acc.Level < access.Meta {
			writeErr(w, http.StatusNotFound, "agent not found")
			return
		}
		if !rule.allows(acc, m, p, agent) {
			writeErr(w, http.StatusForbidden, "your access to this agent does not allow this")
			return
		}
		ctx := context.WithValue(r.Context(), agentKey, agent)
		ctx = context.WithValue(ctx, accessKey, agentAccessCtx{acc: acc, model: m})
		next(w, r.WithContext(ctx))
	})
}

// levelsFor is the access of the principal to every agent of the
// organisation, for a list to filter by.
func (s *Server) levelsFor(r *http.Request) (access.Levels, error) {
	p := principalFrom(r)
	return s.accessStore().LevelsFor(r.Context(), p.OrgID, p.ID, p.Role)
}

// visibleLevels is levelsFor for a handler: on an error it has answered.
func (s *Server) visibleLevels(w http.ResponseWriter, r *http.Request) (access.Levels, bool) {
	lv, err := s.levelsFor(r)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "access cannot be checked")
		return lv, false
	}
	return lv, true
}

// keepVisible drops the entries whose agent the seat does not see at level
// min. Under the open model it returns xs unchanged.
func keepVisible[T any](lv access.Levels, min access.Level, xs []T, agentOf func(T) uuid.UUID) []T {
	if lv.All(min) {
		return xs
	}
	out := xs[:0:0]
	for _, x := range xs {
		if lv.Sees(agentOf(x), min) {
			out = append(out, x)
		}
	}
	return out
}

// metaOnly reduces an agent to what Meta may know: the record an
// organisation administers (name, owner, state, budget, kill switch), not
// its profile — function, contact data and responsibilities say what it
// works on.
func metaOnly(a agents.Agent) agents.Agent {
	a.Profile = org.Profile{}
	a.Services = nil
	a.RunnerTags = nil
	return a
}

// accessName is the level as the API names it: what the interface may offer.
func accessName(acc access.Access) string { return acc.Level.String() }

// mayGiveWork answers whether the principal may give work to an agent: the
// manage roles under the open model, Work on the agent under the scoped one.
func (s *Server) mayGiveWork(ctx context.Context, p identity.Principal, agentID uuid.UUID) (bool, error) {
	acc, m, err := s.accessStore().For(ctx, p.OrgID, p.ID, p.Role, agentID)
	if err != nil {
		return false, err
	}
	if m == access.ModelOpen {
		return darfArbeitGeben(p.Role), nil
	}
	return acc.Level >= access.Work, nil
}

// mayDecideApproval is who decides an approval (FR-004). Under the open model
// the manage roles and security, as before. Under the scoped model security
// always; a guard-rail gate otherwise only the agent's owner — a central rule
// asked for a look that work alone does not give; a work gate whoever may
// give the agent work.
func mayDecideApproval(m access.Model, role string, acc access.Access, origin string) bool {
	if role == identity.RoleSecurity {
		return true
	}
	if m != access.ModelScoped {
		return darfArbeitGeben(role)
	}
	if origin == observability.OriginWork {
		return acc.Level >= access.Work
	}
	return acc.Level >= access.Own
}
