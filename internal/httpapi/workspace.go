package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/identity"
	"covey/internal/notify"
	"covey/internal/settings"
	"covey/internal/workspace"
)

// Personal workspaces (#948): what the seat in one may do, the person's view
// of it, and the operator's.

// workspaceRoutes are the changes a personal workspace takes outside of its
// agents. A list of what is there rather than of what is not: a new setting of
// an organisation stays out until somebody decides otherwise. Reading is not
// listed, it shows a person their own workspace.
var workspaceRoutes = []string{
	"POST /api/v1/agents", "POST /api/v1/agents/import", "POST /api/v1/names/roll",
	"POST /api/v1/templates/{id}/instantiate", mcpRoute,
	"POST /api/v1/approvals/{id}/decide", "POST /api/v1/improvements/{id}/decide", "POST /api/v1/dream-actions/{id}/undo",
	// Connecting an account: switching the system on and storing its secret.
	"PATCH /api/v1/targets/{name}", "POST /api/v1/targets/{name}/probe",
}

// workspaceAreas are the same for everything below a path.
var workspaceAreas = []string{
	"/api/v1/agents/{id}", "/api/v1/conversations", "/api/v1/tasks/{id}", "/api/v1/memories/{id}",
	"/api/v1/stages/{id}", "/api/v1/secrets/{key}", "/api/v1/me/",
}

// workspaceAgentOff is what an agent has in an organisation and not here: who
// answers for it, and what it runs on, which the platform pays for and hosts.
var workspaceAgentOff = []string{
	"access", "owner", "break-glass", "supervisor", "department", "runtime", "runtime-instance",
	"sandbox-image", "runner-tags", "services", "egress", "webhook",
}

func workspaceRoute(r *http.Request) bool {
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		return true
	}
	if slices.Contains(workspaceRoutes, r.Pattern) {
		return true
	}
	_, path, _ := strings.Cut(r.Pattern, " ")
	if rest, ok := strings.CutPrefix(path, "/api/v1/agents/{id}/"); ok {
		first, _, _ := strings.Cut(rest, "/")
		return !slices.Contains(workspaceAgentOff, first)
	}
	for _, area := range workspaceAreas {
		if strings.HasPrefix(path, area) {
			return true
		}
	}
	return false
}

// inspectorMay: an operator in somebody else's workspace reads, and goes back.
func inspectorMay(r *http.Request) bool {
	switch r.Method {
	case http.MethodGet, http.MethodHead:
		return true
	case http.MethodDelete:
		return strings.HasPrefix(r.URL.Path, "/api/v1/platform/workspaces/")
	}
	return r.URL.Path == "/api/v1/auth/switch-org"
}

// workspaceSeat takes the seat away from a session or key in a personal
// workspace once the installation has them switched off.
func (s *Server) workspaceSeat(ctx context.Context, p identity.Principal) identity.Principal {
	if p.Personal && !s.Settings.PersonalOn(ctx) {
		p.ID, p.OrgID, p.Role, p.Personal = uuid.Nil, uuid.Nil, "", false
	}
	return p
}

// ensureWorkspace gives the account its workspace. A failure is logged and
// tried again the next time; nobody is kept from signing in by it.
func (s *Server) ensureWorkspace(r *http.Request, accountID uuid.UUID) {
	if s.Workspaces == nil {
		return
	}
	if err := s.Workspaces.Ensure(r.Context(), accountID, langFrom(r)); err != nil {
		s.Log.Warn("personal workspace not set up", "account", accountID, "err", err)
	}
}

// startSeat is where a sign-in with a password begins.
func (s *Server) startSeat(r *http.Request, p identity.Principal) uuid.UUID {
	s.ensureWorkspace(r, p.AccountID)
	seat, err := s.sessions().StartSeat(r.Context(), p.AccountID, s.Workspaces != nil && s.Settings.PersonalOn(r.Context()))
	if err != nil {
		s.Log.Warn("last organisation not read", "account", p.AccountID, "err", err)
		return p.ID
	}
	return seat
}

// handleMyWorkspace — GET /me/workspace: the allowance of the workspace the
// caller is in, and who looked into it.
func (s *Server) handleMyWorkspace(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	if s.Workspaces == nil || !(p.Personal || p.Inspecting) {
		writeErr(w, http.StatusNotFound, "not found")
		return
	}
	al, err := s.Workspaces.Allowance(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	looks, err := s.Workspaces.Inspections(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	room, asked, err := s.Workspaces.Room(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	owner, err := s.Workspaces.Owner(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, struct {
		workspace.Allowance
		Owner     string `json:"owner"`
		Open      bool   `json:"open"`
		MaxAgents int    `json:"max_agents"`
		// Upgrade: the person can ask for more here (#1000).
		Upgrade     bool                   `json:"upgrade"`
		UpgradeAt   *time.Time             `json:"upgrade_at,omitempty"`
		Inspections []workspace.Inspection `json:"inspections"`
	}{al, owner, al.Open(), room, p.Personal && s.upgradeContact(r.Context()) != "", asked, looks})
}

// --- the operator's side ---

func (s *Server) handleListWorkspaces(w http.ResponseWriter, r *http.Request) {
	if s.Workspaces == nil {
		writeErr(w, http.StatusNotFound, "not found")
		return
	}
	list, err := s.Workspaces.List(r.Context())
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, list)
}

// handleWorkspaceTotal — GET /platform/workspaces/total: what the workspaces on
// the standard limit used together this month, and may use (#1002).
func (s *Server) handleWorkspaceTotal(w http.ResponseWriter, r *http.Request) {
	if s.Workspaces == nil {
		writeErr(w, http.StatusNotFound, "not found")
		return
	}
	t, err := s.Workspaces.Total(r.Context())
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, t)
}

// handleSetWorkspaceLimit — PATCH {"limit_usd": 20, "max_agents": 5}: either or
// both; null is the default again.
func (s *Server) handleSetWorkspaceLimit(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil || s.Workspaces == nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Limit  json.RawMessage `json:"limit_usd"`
		Agents json.RawMessage `json:"max_agents"`
	}
	if err := readJSON(r, &in); err != nil || len(in.Limit)+len(in.Agents) == 0 {
		writeErr(w, http.StatusBadRequest, "limit_usd or max_agents is required: a number, or null for the default")
		return
	}
	// Both are read before either is stored.
	var limit *float64
	if len(in.Limit) > 0 && string(in.Limit) != "null" {
		v, err := settings.ParseLimit(string(in.Limit))
		if err != nil {
			writeErr(w, http.StatusBadRequest, fmt.Sprintf("limit_usd has to be between 0 and %d", settings.MaxPersonalLimit))
			return
		}
		limit = &v
	}
	var room *int
	if len(in.Agents) > 0 && string(in.Agents) != "null" {
		v, err := strconv.Atoi(string(in.Agents))
		if err != nil || v < 0 || v > workspace.MostAgents {
			writeErr(w, http.StatusBadRequest, fmt.Sprintf("max_agents has to be a whole number between 0 and %d", workspace.MostAgents))
			return
		}
		room = &v
	}
	if len(in.Limit) > 0 {
		if err := s.Workspaces.SetLimit(r.Context(), id, limit); err != nil {
			mapErr(w, err)
			return
		}
	}
	if len(in.Agents) > 0 {
		if err := s.Workspaces.SetMaxAgents(r.Context(), id, room); err != nil {
			mapErr(w, err)
			return
		}
	}
	s.Log.Info("workspace limit set", "workspace", id, "limit", string(in.Limit), "agents", string(in.Agents), "by", principalFrom(r).AccountID)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleInspectWorkspace — POST {"reason": …}: opens a workspace for an hour,
// to read. The person is told, and sees the entry for good.
func (s *Server) handleInspectWorkspace(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil || s.Workspaces == nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Reason string `json:"reason"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	p := principalFrom(r)
	look, err := s.Workspaces.Inspect(r.Context(), id, p.AccountID, in.Reason)
	if errors.Is(err, workspace.ErrReason) {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	s.Log.Warn("workspace opened by an operator", "workspace", id, "by", p.AccountID, "until", look.ExpiresAt)
	if s.Orch != nil && s.Orch.Notify != nil {
		if err := s.Orch.Notify.Emit(r.Context(), notify.Event{
			OrgID: id, Class: notify.ClassOps, Kind: notify.KindBreakGlass, SubjectID: &look.ID,
			Title: fmt.Sprintf("%s opened your personal workspace: %s", look.Inspector, look.Reason),
			Link:  "/settings/workspace",
		}); err != nil {
			s.Log.Error("the owner of a workspace was not told that it was opened", "workspace", id, "err", err)
		}
	}
	writeJSON(w, http.StatusCreated, look)
}

func (s *Server) handleLeaveWorkspace(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil || s.Workspaces == nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Workspaces.Leave(r.Context(), id, principalFrom(r).AccountID); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}
