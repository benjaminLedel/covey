package httpapi

import (
	"errors"
	"fmt"
	"net/http"
	"slices"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"covey/internal/access"
	"covey/internal/identity"
	"covey/internal/notify"
	"covey/internal/orchestrator"
)

/* The access API (FR-004): an agent's visibility and grants, the
   organisation's switch with a preview of what it changes, and break glass.
   Every change here is a write and lands in the audit trail (auditmw.go). */

// handleGetAgentAccess shows who has access to an agent and how, and what
// the reading seat itself may do with it.
func (s *Server) handleGetAgentAccess(w http.ResponseWriter, r *http.Request) {
	a := agentFrom(r)
	acc, m := accessFrom(r)
	st, err := s.accessStore().SettingsOf(r.Context(), a.OrgID, a.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"model":            m,
		"access":           accessName(acc),
		"break_glass":      acc.BreakGlass,
		"owner_id":         a.OwnerID,
		"supervisor_id":    a.SupervisorID,
		"department_id":    a.DepartmentID,
		"visibility":       st.Visibility,
		"visibility_level": st.VisibilityLevel,
		"grants":           st.Grants,
	})
}

// handlePutAgentAccess replaces an agent's visibility and grants. Who owns it
// decides; the grants it hands out cannot exceed what it holds itself, and
// nobody but the owner and org_admin hands out own.
func (s *Server) handlePutAgentAccess(w http.ResponseWriter, r *http.Request) {
	a := agentFrom(r)
	p := principalFrom(r)
	var in access.Settings
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	if in.VisibilityLevel == "" {
		// A department works together; the whole organisation looks on.
		in.VisibilityLevel = "view"
		if in.Visibility == access.Department {
			in.VisibilityLevel = "work"
		}
	}
	// Turning an agent private is keeping a private agent: the organisation's
	// rule and limit apply — except to org_admin, who sets the rule, and to an
	// agent that is private already.
	if in.Visibility == access.Private && a.Visibility != string(access.Private) &&
		p.Role != identity.RoleOrgAdmin && !s.privateAllowed(w, r) {
		return
	}
	// Opening a private agent to a wider circle is the organisation's call
	// where it says so (organizations.private_sharing).
	if a.Visibility == string(access.Private) && in.Visibility != access.Private && p.Role != identity.RoleOrgAdmin {
		o, err := s.readOrgAccess(r, a.OrgID)
		if err != nil {
			mapErr(w, err)
			return
		}
		if o.PrivateSharing != "owner" {
			writeErr(w, http.StatusForbidden, "in this organisation only an org admin opens a private agent to a department or everyone; grant single people instead, or ask an org admin")
			return
		}
	}
	if err := s.accessStore().SetSettings(r.Context(), a.OrgID, a.ID, p.ID, in); err != nil {
		writeAccessErr(w, err)
		return
	}
	s.publishAccessChange(a.OrgID)
	st, err := s.accessStore().SettingsOf(r.Context(), a.OrgID, a.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, st)
}

// handleSetAgentOwner transfers an agent: by its owner, or by org_admin —
// the way back for an agent whose owner has left.
func (s *Server) handleSetAgentOwner(w http.ResponseWriter, r *http.Request) {
	a := agentFrom(r)
	var in struct {
		OwnerID uuid.UUID `json:"owner_id"`
	}
	if err := readJSON(r, &in); err != nil || in.OwnerID == uuid.Nil {
		writeErr(w, http.StatusBadRequest, "owner_id is required")
		return
	}
	if a.OwnerID != nil && *a.OwnerID == in.OwnerID {
		writeJSON(w, http.StatusOK, map[string]any{"owner_id": in.OwnerID})
		return
	}
	// A private agent stays private: whoever takes it on keeps a private
	// agent, so the organisation's rule and limit apply to them — except
	// when org_admin hands it on, who sets the rule.
	if a.Visibility == string(access.Private) && principalFrom(r).Role != identity.RoleOrgAdmin {
		var role string
		err := s.Pool.QueryRow(r.Context(), `SELECT role FROM humans WHERE id=$1 AND org_id=$2`,
			in.OwnerID, a.OrgID).Scan(&role)
		if errors.Is(err, pgx.ErrNoRows) {
			writeErr(w, http.StatusBadRequest, "no such person in this organisation")
			return
		}
		if err != nil {
			mapErr(w, err)
			return
		}
		if !s.privateAllowedFor(w, r, in.OwnerID, role, false) {
			return
		}
	}
	if err := s.accessStore().SetOwner(r.Context(), a.OrgID, a.ID, in.OwnerID); err != nil {
		writeAccessErr(w, err)
		return
	}
	s.publishAccessChange(a.OrgID)
	if p := principalFrom(r); p.ID != in.OwnerID && s.Orch != nil && s.Orch.Notify != nil {
		_ = s.Orch.Notify.Emit(r.Context(), notify.Event{
			OrgID: a.OrgID, AgentID: a.ID, Class: notify.ClassOps, Kind: notify.KindOwnerChanged,
			Title: fmt.Sprintf("%s handed %s on to you", p.Email, a.DisplayName),
			Link:  "/agents/" + a.ID.String(),
		})
	}
	writeJSON(w, http.StatusOK, map[string]any{"owner_id": in.OwnerID})
}

// handleBreakGlass opens an agent for security or an auditor, with a reason,
// for BreakGlassFor. It is recorded, audited and told to the agent's owner:
// a private agent stays private from colleagues, not from an investigation,
// and not silently either.
func (s *Server) handleBreakGlass(w http.ResponseWriter, r *http.Request) {
	a := agentFrom(r)
	p := principalFrom(r)
	var in struct {
		Reason string `json:"reason"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	until, err := s.accessStore().OpenBreakGlass(r.Context(), a.OrgID, a.ID, p.ID, in.Reason)
	if err != nil {
		writeAccessErr(w, err)
		return
	}
	if s.Orch != nil && s.Orch.Notify != nil {
		_ = s.Orch.Notify.Emit(r.Context(), notify.Event{
			OrgID: a.OrgID, AgentID: a.ID, Class: notify.ClassOps, Kind: notify.KindBreakGlass,
			Title: fmt.Sprintf("%s opened %s for an investigation: %s", p.Email, a.DisplayName, in.Reason),
			Link:  "/agents/" + a.ID.String(),
		})
	}
	writeJSON(w, http.StatusCreated, map[string]any{"expires_at": until})
}

// orgAccess is the organisation's access settings.
type orgAccess struct {
	Model              access.Model `json:"model"`
	PrivateAgents      string       `json:"private_agents"`
	PrivateAgentMax    int          `json:"private_agent_max"`
	PrivateAgentBudget float64      `json:"private_agent_budget_usd"`
	PrivateSharing     string       `json:"private_sharing"`
	// PersonalComputers lets people have their agents work on their own
	// computer (#885).
	PersonalComputers bool `json:"personal_computers"`
}

func (s *Server) readOrgAccess(r *http.Request, orgID uuid.UUID) (orgAccess, error) {
	var o orgAccess
	var m string
	err := s.Pool.QueryRow(r.Context(), `SELECT access_model, private_agents, private_agent_max,
		private_agent_budget_usd::float8, private_sharing, personal_computers FROM organizations WHERE id=$1`, orgID).
		Scan(&m, &o.PrivateAgents, &o.PrivateAgentMax, &o.PrivateAgentBudget, &o.PrivateSharing, &o.PersonalComputers)
	o.Model = access.Model(m)
	return o, err
}

func (s *Server) handleGetOrgAccess(w http.ResponseWriter, r *http.Request) {
	o, err := s.readOrgAccess(r, principalFrom(r).OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, o)
}

// handlePutOrgAccess changes the organisation's access settings. Fields left
// out keep their value.
func (s *Server) handlePutOrgAccess(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Model              *access.Model `json:"model"`
		PrivateAgents      *string       `json:"private_agents"`
		PrivateAgentMax    *int          `json:"private_agent_max"`
		PrivateAgentBudget *float64      `json:"private_agent_budget_usd"`
		PrivateSharing     *string       `json:"private_sharing"`
		PersonalComputers  *bool         `json:"personal_computers"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	if in.Model != nil && *in.Model != access.ModelOpen && *in.Model != access.ModelScoped {
		writeErr(w, http.StatusBadRequest, "model has to be open or scoped")
		return
	}
	if in.PrivateAgents != nil && !slices.Contains([]string{"nobody", "agent_owner", "member"}, *in.PrivateAgents) {
		writeErr(w, http.StatusBadRequest, "private_agents has to be nobody, agent_owner or member")
		return
	}
	if in.PrivateSharing != nil && *in.PrivateSharing != "owner" && *in.PrivateSharing != "org_admin" {
		writeErr(w, http.StatusBadRequest, "private_sharing has to be owner or org_admin")
		return
	}
	if (in.PrivateAgentMax != nil && *in.PrivateAgentMax < 0) || (in.PrivateAgentBudget != nil && *in.PrivateAgentBudget < 0) {
		writeErr(w, http.StatusBadRequest, "limits cannot be negative")
		return
	}
	var model *string
	if in.Model != nil {
		m := string(*in.Model)
		model = &m
	}
	if _, err := s.Pool.Exec(r.Context(), `UPDATE organizations SET
		access_model = coalesce($2, access_model),
		private_agents = coalesce($3, private_agents),
		private_agent_max = coalesce($4, private_agent_max),
		private_agent_budget_usd = coalesce($5, private_agent_budget_usd),
		private_sharing = coalesce($6, private_sharing),
		personal_computers = coalesce($7, personal_computers)
		WHERE id=$1`, p.OrgID, model, in.PrivateAgents, in.PrivateAgentMax, in.PrivateAgentBudget, in.PrivateSharing, in.PersonalComputers); err != nil {
		mapErr(w, err)
		return
	}
	s.publishAccessChange(p.OrgID)
	s.handleGetOrgAccess(w, r)
}

// accessChange is one line of the preview: a person whose access to an agent
// the switch to the scoped model changes.
type accessChange struct {
	HumanID   uuid.UUID `json:"human_id"`
	Email     string    `json:"email"`
	AgentID   uuid.UUID `json:"agent_id"`
	AgentName string    `json:"agent_name"`
	From      string    `json:"from"`
	To        string    `json:"to"`
}

// handleOrgAccessPreview answers what the switch to the scoped model would
// change, before anybody flips it: "these people lose work access to these
// agents". Only losses are listed; under the open model nobody holds less
// than view, and the scoped model hands out more only by grants made on
// purpose.
func (s *Server) handleOrgAccessPreview(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	ctx := r.Context()
	humans, err := s.Org.ListHumans(ctx, p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	list, err := s.Registry.List(ctx, p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	names := map[uuid.UUID]string{}
	for _, a := range list {
		names[a.ID] = a.DisplayName
	}
	changes := []accessChange{}
	for _, h := range humans {
		role := identity.NormalizeRole(h.Role)
		before := access.Compute(access.ModelOpen, access.Seat{ID: h.ID, Role: role}, access.AgentFacts{}, nil, false)
		after, err := s.accessStore().ScopedLevelsFor(ctx, p.OrgID, h.ID, role)
		if err != nil {
			mapErr(w, err)
			return
		}
		for _, a := range list {
			to := after.Of(a.ID)
			if to.Level < before.Level {
				changes = append(changes, accessChange{
					HumanID: h.ID, Email: h.Email, AgentID: a.ID, AgentName: names[a.ID],
					From: before.Level.String(), To: to.Level.String(),
				})
			}
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"changes": changes})
}

// privateAllowed checks that the organisation lets this seat keep a private
// agent, and that the seat is within its limit. On a refusal it has answered.
func (s *Server) privateAllowed(w http.ResponseWriter, r *http.Request) bool {
	p := principalFrom(r)
	return s.privateAllowedFor(w, r, p.ID, p.Role, true)
}

// privateAllowedFor is privateAllowed for any person of the caller's
// organisation, the one who would keep the private agent: the caller
// themselves (self) or the person an agent is handed on to.
func (s *Server) privateAllowedFor(w http.ResponseWriter, r *http.Request, keeper uuid.UUID, role string, self bool) bool {
	p := principalFrom(r)
	o, err := s.readOrgAccess(r, p.OrgID)
	if err != nil {
		mapErr(w, err)
		return false
	}
	switch o.PrivateAgents {
	case "member":
	case "agent_owner":
		if !slices.Contains(manageRoles, role) {
			msg := "this organisation lets only agent owners keep private agents"
			if !self {
				msg += "; this person is no agent owner"
			}
			writeErr(w, http.StatusForbidden, msg)
			return false
		}
	default:
		writeErr(w, http.StatusForbidden, "this organisation does not allow private agents")
		return false
	}
	if o.PrivateAgentMax > 0 {
		var n int
		if err := s.Pool.QueryRow(r.Context(), `SELECT count(*) FROM agents
			WHERE org_id=$1 AND owner_id=$2 AND visibility='private'`, p.OrgID, keeper).Scan(&n); err != nil {
			mapErr(w, err)
			return false
		}
		if n >= o.PrivateAgentMax {
			who := "you already keep"
			if !self {
				who = "this person already keeps"
			}
			writeErr(w, http.StatusConflict, fmt.Sprintf("%s %d private agents, the limit of this organisation", who, n))
			return false
		}
	}
	return true
}

func writeAccessErr(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, access.ErrInvalid):
		writeErr(w, http.StatusBadRequest, err.Error())
	case errors.Is(err, pgx.ErrNoRows):
		writeErr(w, http.StatusNotFound, "not found")
	default:
		mapErr(w, err)
	}
}

// breakGlassRoles may open an agent for an investigation.
var breakGlassRoles = []string{identity.RoleSecurity, identity.RoleAuditor}

// publishAccessChange tells every open client of the organisation to read its
// lists again: who sees what has changed. Without an agent id, so that it
// reaches the ones who just lost an agent as well.
func (s *Server) publishAccessChange(orgID uuid.UUID) {
	if s.Orch != nil {
		s.Orch.Events().PublishRoster(orgID, uuid.Nil, orchestrator.RosterAccess)
	}
}
