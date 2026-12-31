package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/access"
	"covey/internal/agents"
	"covey/internal/backlog"
	"covey/internal/daemon"
	"covey/internal/doctor"
	"covey/internal/guardrails"
	"covey/internal/identity"
	"covey/internal/memory"
	"covey/internal/observability"
	"covey/internal/orchestrator"
	"covey/internal/runner"
	"covey/internal/runtimes"
	"covey/internal/sandbox"
	"covey/internal/secrets"
)

// --- Agents ---

func (s *Server) handleListAgents(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	list, err := s.Registry.List(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if list == nil {
		list = []agents.Agent{}
	}
	lv, ok := s.visibleLevels(w, r)
	if !ok {
		return
	}
	list = keepVisible(lv, access.Meta, list, func(a agents.Agent) uuid.UUID { return a.ID })
	phasen := s.phases()
	sorgen := map[uuid.UUID]orchestrator.WakeTrouble{}
	if s.Orch != nil {
		sorgen = s.Orch.WakeTroubles()
	}
	hosts := s.agentHosts(r)
	out := make([]agentWithPhase, 0, len(list))
	for _, a := range list {
		acc := lv.Of(a.ID)
		if acc.Level < access.View {
			a = metaOnly(a)
		}
		e := agentWithPhase{Agent: a, Access: accessName(acc), Host: hosts[a.ID]}
		if ph, ok := phasen[a.ID]; ok {
			p := ph
			e.Phase = &p
		}
		if t, ok := sorgen[a.ID]; ok {
			w := t
			e.Wake = &w
		}
		out = append(out, e)
	}
	writeJSON(w, http.StatusOK, out)
}

// agentWithPhase attaches to an agent what it is waiting for in this moment: an
// image being pulled, a home being created, a home being written back.
//
// That does not belong in agents.Agent — the agent is a record, the phase is
// live state from the data plane and stands in no table. They are merged only
// for the view, embedded so that the agent stays flat in the JSON.
//
// A pointer, because "nothing right now" is not the same as a phase with empty
// fields: the normal case is that an agent waits for nothing.
type agentWithPhase struct {
	agents.Agent
	// Access is what the reading seat may do with the agent (FR-004): meta,
	// view, work or own. The interfaces offer only what it allows.
	Access string        `json:"access"`
	Phase  *runner.Phase `json:"phase,omitempty"`
	// Wake is set for an agent that cannot be woken: how often it has failed,
	// what it said, and when the next attempt is due.
	//
	// Without it the interface has one word for two states. An agent that has
	// failed 900 times reads as "sleeping", exactly like the seven healthy
	// ones beside it, and the reason lives in the raw events (#139). A status
	// nobody is shown is a status nobody acts on.
	Wake *orchestrator.WakeTrouble `json:"wake_trouble,omitempty"`
	// Host is the person's computer the agent works on (#885); absent for one
	// on the organisation's own hosts. Only in the list, where it marks who
	// stops working when a laptop is closed.
	Host *agentHostView `json:"host,omitempty"`
	// BudgetSpentUSD is the spend in the current period of the agent's own
	// budget (budget_period): this month's cost for a monthly cap, the whole
	// history otherwise. Only on the single-agent view and only with a cap —
	// the figure a cap is read against (#781).
	BudgetSpentUSD *float64 `json:"budget_spent_usd,omitempty"`
	// Asked is how many questions of the last 30 days stopped the agent's work
	// until a person answered (#1060). Only on the single-agent view.
	Asked *int `json:"asked_30d,omitempty"`
}

// phases: what the hosts are doing right now, or nothing when this installation
// has no pool (the tests wire the server in without a data plane).
func (s *Server) phases() map[uuid.UUID]runner.Phase {
	if s.RunnerPool == nil {
		return nil
	}
	return s.RunnerPool.Phases.All()
}

func (s *Server) handleCreateAgent(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Slug        string `json:"slug"`
		DisplayName string `json:"display_name"`
		Runtime     string `json:"runtime"`
		// Visibility (FR-004): private, department or org. Empty: org for the
		// manage roles, as before, private for everybody else.
		Visibility string      `json:"visibility"`
		Look       agents.Look `json:"look"`
	}
	if err := readJSON(r, &in); err != nil || in.Slug == "" || in.DisplayName == "" {
		writeErr(w, http.StatusBadRequest, "slug and display_name are required")
		return
	}
	if err := in.Look.Check(); err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	manages := slices.Contains(manageRoles, p.Role)
	if in.Visibility == "" {
		in.Visibility = string(access.Org)
		if !manages {
			in.Visibility = string(access.Private)
		}
	}
	if !access.ValidVisibility(in.Visibility) {
		writeErr(w, http.StatusBadRequest, "visibility has to be private, department or org")
		return
	}
	if in.Visibility == string(access.Private) {
		if !s.privateAllowed(w, r) {
			return
		}
	} else if !manages {
		writeErr(w, http.StatusForbidden, "only org_admin and agent_owner create agents for the organisation; a private agent is yours to create where the organisation allows it")
		return
	}
	// As a draft (spec/20). "Finish it later" left behind an agent that was
	// half configured and already live — and that is exactly the path along
	// which the least configuration happens: a slug, a name, nothing else.
	// Only setting it up makes it a colleague.
	a, err := s.Registry.CreateDraft(r.Context(), p.OrgID, in.Slug, in.DisplayName, in.Runtime, &p.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if in.Look != (agents.Look{}) {
		if a, err = s.Registry.UpdateProfile(r.Context(), p.OrgID, a.ID, agents.ProfileUpdate{Look: &in.Look}); err != nil {
			mapErr(w, err)
			return
		}
	}
	if in.Visibility != string(access.Org) {
		if err := s.accessStore().SetSettings(r.Context(), p.OrgID, a.ID, p.ID,
			access.Settings{Visibility: access.Visibility(in.Visibility), VisibilityLevel: "work"}); err != nil {
			mapErr(w, err)
			return
		}
		a.Visibility, a.VisibilityLevel = in.Visibility, "work"
	}
	// Every agent starts out with a default board. Best-effort: the agent is
	// already created, a seeding error must not topple that.
	if err := s.Backlog.SeedDefaultStages(r.Context(), a.ID); err != nil {
		s.Log.Warn("seeding default stages failed", "agent", a.ID, "err", err)
	}
	// And on a workplace, set up from whatever is already deposited. The simple
	// case — one token, one agent — must not require creating a contract by
	// hand first; that model earns its keep with the SECOND credential and
	// should carry the first one silently (spec/18).
	s.attachDefaultRuntime(r.Context(), p.OrgID, a)
	writeJSON(w, http.StatusCreated, a)
}

func (s *Server) handleGetAgent(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	a, err := s.Registry.Get(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	acc, _ := accessFrom(r)
	if acc.Level < access.View {
		a = metaOnly(a)
	}
	out := agentWithPhase{Agent: a, Access: accessName(acc)}
	if s.RunnerPool != nil {
		if ph, ok := s.RunnerPool.Phases.Of(a.ID); ok {
			out.Phase = &ph
		}
	}
	if s.Orch != nil {
		if t, _ := s.Orch.WakeBlocked(a.ID); t != nil {
			out.Wake = t
		}
	}
	if a.BudgetUSD > 0 && s.Obs != nil {
		if spent, err := s.Obs.CostSince(r.Context(), a.ID, guardrails.PeriodStart(a.BudgetPeriod, time.Now())); err == nil {
			out.BudgetSpentUSD = &spent
		}
	}
	if acc.Level >= access.View && s.Backlog != nil {
		if n, err := s.Backlog.QuestionsSince(r.Context(), a.ID, time.Now().AddDate(0, 0, -30)); err == nil {
			out.Asked = &n
		}
	}
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) handleDeleteAgent(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	// What covey provisioned for the agent is revoked first (#791): the
	// agent's secrets go with it, and the ids to revoke by with them. A
	// failure is reported to a person, and does not keep the agent.
	if s.Orch != nil {
		if a, err := s.Registry.Get(r.Context(), id); err == nil && a.OrgID == p.OrgID {
			s.Orch.DeprovisionAccess(r.Context(), a)
		}
	}
	if err := s.Registry.Delete(r.Context(), p.OrgID, id); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// --- Config-as-Code (M2) ---

func (s *Server) handleGetConfig(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	cv, err := s.Registry.CurrentConfig(r.Context(), id)
	if errors.Is(err, agents.ErrNotFound) {
		// No version yet: empty files, so that ACCESS.md/EGRESS.md
		// (rendered live) are visible anyway.
		cv = agents.ConfigVersion{AgentID: id, Files: map[string]string{"SOUL.md": "", "HEARTBEAT.md": ""}}
	} else if err != nil {
		mapErr(w, err)
		return
	}
	// ACCESS.md and EGRESS.md are the text view of the UI stores and are
	// rendered live — never served from the version snapshot (configsync.go).
	s.overlayLiveFiles(r.Context(), p.OrgID, id, cv.Files)
	delete(cv.Files, "TOOLS.md") // legacy: absorbed into ACCESS.md
	writeJSON(w, http.StatusOK, cv)
}

func (s *Server) handlePutConfig(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Files map[string]string `json:"files"`
	}
	if err := readJSON(r, &in); err != nil || len(in.Files) == 0 {
		writeErr(w, http.StatusBadRequest, "files missing")
		return
	}
	s.saveAndApplyConfig(w, r, id, in.Files)
}

// saveAndApplyConfig stores files as a new config version and carries
// ACCESS.md/EGRESS.md over into the UI stores (write-through) — the shared core
// of PUT /config and the bundle config import. Validate and check RBAC first,
// so that a faulty file never produces a version; on success the new
// ConfigVersion (200) is written.
func (s *Server) saveAndApplyConfig(w http.ResponseWriter, r *http.Request, id uuid.UUID, files map[string]string) {
	apply, ok := s.prepareConfigWrite(w, r, id, files)
	if !ok {
		return
	}
	s.commitConfig(w, r, id, files, apply)
}

// prepareConfigWrite checks everything that has to be settled before the first
// write (file formats, RBAC for tools/egress) and returns the write-through
// function. Errors have already been answered; ok=false means: do nothing more.
//
// Separate from the writing because the bundle import also creates skills
// alongside, and both need a common order: ALL checks first, then all side
// effects. Otherwise a 403 on the config leaves already created skills behind,
// and the caller believes nothing happened.
func (s *Server) prepareConfigWrite(w http.ResponseWriter, r *http.Request, id uuid.UUID,
	files map[string]string) (func(context.Context) error, bool) {
	p := principalFrom(r)
	if _, ok := files["TOOLS.md"]; ok {
		writeErr(w, http.StatusBadRequest, "TOOLS.md has been absorbed into ACCESS.md (tools: attribute per system)")
		return nil, false
	}
	// Validate HEARTBEAT.md up front: a parse error should come back as a 400
	// with a comprehensible message instead of failing later in SaveConfig.
	if _, err := agents.ParseHeartbeat(files["HEARTBEAT.md"]); err != nil {
		writeErr(w, http.StatusBadRequest, "HEARTBEAT.md: "+err.Error())
		return nil, false
	}
	if _, err := agents.ParseKPIs(files["KPIS.md"]); err != nil {
		writeErr(w, http.StatusBadRequest, "KPIS.md: "+err.Error())
		return nil, false
	}
	// Write-through into the UI stores (tools, egress) — validate and check
	// RBAC first, so that a faulty file never produces a version.
	canSecurity := p.Role == identity.RoleOrgAdmin || p.Role == identity.RoleSecurity
	apply, err := s.prepareConfigApply(r.Context(), p.OrgID, id, files, canSecurity)
	if err != nil {
		if errors.Is(err, errNeedsSecurityRole) {
			writeErr(w, http.StatusForbidden, err.Error())
		} else {
			writeErr(w, http.StatusBadRequest, err.Error())
		}
		return nil, false
	}
	return apply, true
}

// commitConfig writes the new version and runs the write-through.
func (s *Server) commitConfig(w http.ResponseWriter, r *http.Request, id uuid.UUID,
	files map[string]string, apply func(context.Context) error) {
	p := principalFrom(r)
	cv, err := s.Registry.SaveConfig(r.Context(), id, files, &p.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if err := apply(r.Context()); err != nil {
		s.Log.Error("config write-through", "agent", id, "err", err)
		writeErr(w, http.StatusInternalServerError, "version saved, but applying it to tools/egress failed: "+err.Error())
		return
	}
	writeJSON(w, http.StatusOK, cv)
}

// handleHeartbeats returns the agent's materialized heartbeats including the
// computed next run — the monitoring view of HEARTBEAT.md.
func (s *Server) handleHeartbeats(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	hbs, err := s.Registry.Heartbeats(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, hbs)
}

// handleFireHeartbeat fires a heartbeat right away, independent of the
// schedule (button in the UI). It creates the backlog task and wakes the agent;
// last_fired_at is advanced, so the regular schedule counts from now.
func (s *Server) handleFireHeartbeat(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	name := r.PathValue("name")
	orgID, body, err := s.Registry.FireHeartbeat(r.Context(), id, name)
	switch {
	case errors.Is(err, agents.ErrHeartbeatPending):
		writeErr(w, http.StatusConflict, "The task of the last run is still open — finish or cancel it first.")
		return
	case errors.Is(err, agents.ErrAgentKilled):
		writeErr(w, http.StatusConflict, "Agent or fleet is stopped — resume it first.")
		return
	case err != nil:
		mapErr(w, err)
		return
	}
	t, err := s.Backlog.Create(r.Context(), orgID, id, name, body, "heartbeat", 0)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, t)
}

// --- Backlog (M3) ---

func (s *Server) handleBacklog(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	// ?q= searches instead of listing — title, body and what the run left
	// behind, the archive included. Whoever searches is looking for a task that
	// is no longer on the board; a search that stopped at the board's edge would
	// only ever find what one can already see. Without q: the board as before.
	//
	// A task from a conversation shows its text only to who reads that
	// conversation (conversationtasks.go): on the board it stays, redacted;
	// from a search it is left out, since a redacted hit would still answer
	// whether the words were said there.
	leser := s.gespraechsLeser(principalFrom(r))
	var tasks []backlog.Task
	if q := strings.TrimSpace(r.URL.Query().Get("q")); q != "" {
		tasks, err = s.Backlog.SearchByAgent(r.Context(), id, q, backlog.SearchMaxResults)
		tasks = leser.lesbare(r.Context(), tasks)
	} else {
		tasks, err = s.Backlog.ListByAgent(r.Context(), id, r.URL.Query().Get("archived") == "1")
		leser.schwaerzen(r.Context(), tasks)
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	ids := make([]uuid.UUID, 0, len(tasks))
	for _, t := range tasks {
		ids = append(ids, t.ID)
	}
	costs, err := s.Obs.CostByTasks(r.Context(), ids)
	if err != nil {
		mapErr(w, err)
		return
	}
	out := make([]taskWithCost, 0, len(tasks))
	for _, t := range tasks {
		e := taskWithCost{Task: t}
		if c, ok := costs[t.ID]; ok {
			e.CostUSD = &c.TotalUSD
			e.CostEntries = c.Entries
		}
		out = append(out, e)
	}
	writeJSON(w, http.StatusOK, out)
}

// taskWithCost attaches to a backlog task what its run cost. The number does
// not belong in backlog.Task — the backlog knows nothing of costs, that is the
// observability. It is merged here only for the view, embedded so that the task
// stays flat in the JSON.
//
// CostUSD is a pointer: a task that has not run yet has no costs — and that is
// not $0.00 but "nothing yet". The interface then hides the field instead of
// claiming a zero.
type taskWithCost struct {
	backlog.Task
	CostUSD     *float64 `json:"cost_usd,omitempty"`
	CostEntries int64    `json:"cost_entries,omitempty"`
}

func (s *Server) handleCreateTask(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	var in struct {
		Title    string `json:"title"`
		Body     string `json:"body"`
		Priority int    `json:"priority"`
	}
	if err := readJSON(r, &in); err != nil || in.Title == "" {
		writeErr(w, http.StatusBadRequest, "title is required")
		return
	}
	t, err := s.Backlog.CreateBy(r.Context(), p.OrgID, id, p.ID, in.Title, in.Body, "manual:"+p.Email, in.Priority)
	if err != nil {
		mapErr(w, err)
		return
	}
	s.publishTask(t)
	writeJSON(w, http.StatusCreated, t)
}

func (s *Server) handleCancelTask(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	t, err := s.Backlog.Cancel(r.Context(), id, "discarded by "+p.Email)
	if err != nil {
		mapErr(w, err)
		return
	}
	s.publishTask(t)
	writeJSON(w, http.StatusOK, t)
}

// handlePutOffTask moves the moment before which an open task is not started
// (#956); without one it starts now.
func (s *Server) handlePutOffTask(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Until *time.Time `json:"until"`
	}
	if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid body")
		return
	}
	note := "started now"
	if in.Until != nil {
		if !in.Until.After(time.Now()) {
			writeErr(w, http.StatusBadRequest, "the time is over")
			return
		}
		note = "put off until " + in.Until.UTC().Format(time.RFC3339)
	}
	t, err := s.Backlog.PutOff(r.Context(), id, in.Until, principalFrom(r).Email, note)
	if err != nil {
		mapErr(w, err)
		return
	}
	s.publishTask(t)
	writeJSON(w, http.StatusOK, t)
}

// handleRetryTask schedules a failed/discarded task again.
func (s *Server) handleRetryTask(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	t, err := s.Backlog.Retry(r.Context(), id, "rescheduled by "+p.Email)
	if err != nil {
		mapErr(w, err)
		return
	}
	s.publishTask(t)
	writeJSON(w, http.StatusOK, t)
}

// handleArchiveTask hides a terminal task from the active backlog.
func (s *Server) handleArchiveTask(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	t, err := s.Backlog.Archive(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	s.publishTask(t)
	writeJSON(w, http.StatusOK, t)
}

// handleCleanupBacklog archives all terminal tasks of an agent.
func (s *Server) handleCleanupBacklog(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	n, err := s.Backlog.ArchiveTerminal(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]int64{"archived": n})
}

// --- Stages (kanban overlay) ---

func (s *Server) handleListStages(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	stages, err := s.Backlog.ListStages(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	if stages == nil {
		stages = []backlog.Stage{}
	}
	writeJSON(w, http.StatusOK, stages)
}

func (s *Server) handleCreateStage(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Name  string `json:"name"`
		Color string `json:"color"`
	}
	if err := readJSON(r, &in); err != nil || in.Name == "" {
		writeErr(w, http.StatusBadRequest, "name is required")
		return
	}
	st, err := s.Backlog.CreateStage(r.Context(), id, in.Name, in.Color)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, st)
}

func (s *Server) handleUpdateStage(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Name     string `json:"name"`
		Color    string `json:"color"`
		Position int    `json:"position"`
	}
	if err := readJSON(r, &in); err != nil || in.Name == "" {
		writeErr(w, http.StatusBadRequest, "name is required")
		return
	}
	st, err := s.Backlog.UpdateStage(r.Context(), id, in.Name, in.Color, in.Position)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, st)
}

func (s *Server) handleDeleteStage(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Backlog.DeleteStage(r.Context(), id); err != nil {
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) handleReorderStages(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Order []uuid.UUID `json:"order"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "order is required")
		return
	}
	if err := s.Backlog.ReorderStages(r.Context(), id, in.Order); err != nil {
		mapErr(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) handleMoveTask(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		StageID *uuid.UUID `json:"stage_id"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "stage_id missing")
		return
	}
	t, err := s.Backlog.SetTaskStage(r.Context(), id, in.StageID)
	if err != nil {
		mapErr(w, err)
		return
	}
	s.publishTask(t)
	writeJSON(w, http.StatusOK, t)
}

func (s *Server) handleTransitions(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	trs, err := s.Backlog.Transitions(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	// The notes of the transitions carry the agent's question and who
	// answered it — of a task from a conversation, only for who reads it.
	if !s.gespraechsLeser(principalFrom(r)).aufgabeLesbar(r.Context(), id) {
		for i := range trs {
			trs[i].Note = ""
		}
	}
	writeJSON(w, http.StatusOK, trs)
}

// handleTaskNotes returns the agent's proactive notes on a task.
func (s *Server) handleTaskNotes(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	// Of a task from a conversation the notes are the conversation's too:
	// the answers given to it and what the run found.
	if !s.gespraechsLeser(principalFrom(r)).aufgabeLesbar(r.Context(), id) {
		writeJSON(w, http.StatusOK, []backlog.Note{})
		return
	}
	notes, err := s.Backlog.ListNotes(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	if notes == nil {
		notes = []backlog.Note{}
	}
	writeJSON(w, http.StatusOK, notes)
}

// --- Lifecycle control ---

func (s *Server) handleWake(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if a, err := s.Registry.Get(r.Context(), id); err == nil && draftBlocked(w, a) {
		return
	}
	s.Orch.WakeNow(id)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleKill(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Orch.Kill(r.Context(), id); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleResumeAgent(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Registry.SetKilled(r.Context(), id, false); err != nil {
		mapErr(w, err)
		return
	}
	s.Orch.EnsureRunning(id)
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleSetBudget(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		BudgetUSD float64 `json:"budget_usd"`
		// BudgetPeriod is optional; left out, the period stays as it is.
		BudgetPeriod *string `json:"budget_period"`
	}
	if err := readJSON(r, &in); err != nil || in.BudgetUSD < 0 {
		writeErr(w, http.StatusBadRequest, "budget_usd missing")
		return
	}
	var period string
	if in.BudgetPeriod != nil {
		var ok bool
		if period, ok = guardrails.NormalizeBudgetPeriod(strings.TrimSpace(*in.BudgetPeriod)); !ok {
			writeErr(w, http.StatusBadRequest, "budget_period must be \"lifetime\" or \"month\"")
			return
		}
	}
	if err := s.Registry.SetBudget(r.Context(), id, in.BudgetUSD); err != nil {
		mapErr(w, err)
		return
	}
	if period != "" {
		if err := s.Registry.SetBudgetPeriod(r.Context(), id, period); err != nil {
			mapErr(w, err)
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleListRuntimes returns the runtime plugins registered in the daemon
// (spec/12) — the same registry the daemon uses to run them.
func (s *Server) handleListRuntimes(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, daemon.Runtimes())
}

// handleRename changes an agent's display name. The slug stays stable.
// checkDoctorIdentity holds the name and the slug of covey Doctor fixed and
// returns the message for a 409 (empty = fine).
//
// Enforced centrally and not in the interface: a disabled input field is a
// request, not a guard rail. It is not about aesthetics — the doctor may read
// every colleague and propose changes for them, and whoever gave it an
// inconspicuous name would have an agent with these rights that nobody in the
// org chart recognises as one.
//
// Empty arguments mean "not being changed" — that way each of the two
// endpoints can call the same check with its one field.
func (s *Server) checkDoctorIdentity(ctx context.Context, id uuid.UUID, name, slug string) string {
	a, err := s.Registry.Get(ctx, id)
	if err != nil || !agents.IsDoctor(a) {
		// Not a doctor (or not readable) — then the endpoint decides as it
		// did before, including its own error handling.
		return ""
	}
	if name != "" && name != agents.DoctorName {
		return "the operations engineer is always called " + agents.DoctorName + " — the name is part of the platform, not of the organisation"
	}
	if slug != "" && slug != agents.DoctorSlug {
		return "the operations engineer keeps the slug " + agents.DoctorSlug +
			" — renaming it would be the detour around the fixed name"
	}
	return ""
}

func (s *Server) handleRename(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		DisplayName string `json:"display_name"`
	}
	if err := readJSON(r, &in); err != nil || strings.TrimSpace(in.DisplayName) == "" {
		writeErr(w, http.StatusBadRequest, "display_name missing")
		return
	}
	if msg := s.checkDoctorIdentity(r.Context(), id, strings.TrimSpace(in.DisplayName), ""); msg != "" {
		writeErr(w, http.StatusConflict, msg)
		return
	}
	if err := s.Registry.Rename(r.Context(), id, strings.TrimSpace(in.DisplayName)); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleUpdateAgentProfile writes an agent's employee master data — the same
// profile fields as for humans (profilePatch); the values show up in the org
// chart and in the agents' covey/org_chart query.
func (s *Server) handleUpdateAgentProfile(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	var in struct {
		profilePatch
		Look *agents.Look `json:"look"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	if in.Look != nil {
		if err := in.Look.Check(); err != nil {
			writeErr(w, http.StatusBadRequest, err.Error())
			return
		}
	}
	a, err := s.Registry.UpdateProfile(r.Context(), p.OrgID, id, agents.ProfileUpdate{
		JobTitle:         trimPtr(in.JobTitle),
		Identities:       in.Identities,
		Phone:            trimPtr(in.Phone),
		Responsibilities: trimPtr(in.Responsibilities),
		Custom:           in.Custom,
		Look:             in.Look,
	})
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, a)
}

// handleSetSlug changes an agent's slug. It has to be unique within the org.
func (s *Server) handleSetSlug(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Slug string `json:"slug"`
	}
	if err := readJSON(r, &in); err != nil || strings.TrimSpace(in.Slug) == "" {
		writeErr(w, http.StatusBadRequest, "slug missing")
		return
	}
	if msg := s.checkDoctorIdentity(r.Context(), id, "", strings.TrimSpace(in.Slug)); msg != "" {
		writeErr(w, http.StatusConflict, msg)
		return
	}
	if err := s.Registry.SetSlug(r.Context(), id, strings.TrimSpace(in.Slug)); err != nil {
		// Matched against the wording of agents.Registry.SetSlug: a slug already
		// taken or a bad format is a conflict, not a server error.
		if strings.Contains(err.Error(), "already taken") || strings.Contains(err.Error(), "Format") {
			writeErr(w, http.StatusConflict, err.Error())
			return
		}
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleSetRuntime switches an agent's runtime (over to 'mock' for free demos,
// for example). Takes effect at the next task dispatch.
func (s *Server) handleSetRuntime(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Runtime string `json:"runtime"`
	}
	if err := readJSON(r, &in); err != nil || in.Runtime == "" {
		writeErr(w, http.StatusBadRequest, "runtime missing")
		return
	}
	if !daemon.IsRuntime(in.Runtime) {
		writeErr(w, http.StatusBadRequest, "unknown runtime")
		return
	}
	if err := s.Registry.SetRuntime(r.Context(), id, in.Runtime); err != nil {
		mapErr(w, err)
		return
	}
	// The effort belongs to the engine, not to the agent: `xhigh` is a
	// Claude Code level. Whoever changes the engine does not take the level
	// along — otherwise it would still stand in the profile without anyone
	// reading it anymore. Back to the default of the new engine, quietly but
	// not secretly: the field then visibly shows "empty = runtime default".
	a, getErr := s.Registry.Get(r.Context(), id)
	if getErr == nil && !daemon.AcceptsEffort(in.Runtime, a.Effort) {
		if err := s.Registry.SetEffort(r.Context(), id, ""); err != nil {
			s.Log.Warn("effort reset on runtime change", "agent", id, "err", err)
		}
	}
	// The same for the model, and for the same reason: `claude-sonnet-5` is
	// not a model that a gateway has to route. Whoever changes the engine
	// keeps the model choice only when the new engine knows it.
	if getErr == nil && !daemon.AcceptsModel(in.Runtime, a.Model) {
		if err := s.Registry.SetModel(r.Context(), id, ""); err != nil {
			s.Log.Warn("model reset on runtime change", "agent", id, "err", err)
		}
	}
	// And the SEAT, the one of the three that weighs the most: it carries the
	// credentials. Left standing, the agent got the access of a FOREIGN engine
	// brokered — under its variable, with its secret — and the new engine
	// reported "not logged in", which points at the token instead of at the
	// assignment.
	//
	// The move only happens when the seat really does not fit anymore. Whoever
	// sits on the second seat of the same engine on purpose stays there —
	// otherwise saving the engine would undo a choice somebody had made. And
	// because the check hangs on the seat and not on whether the value
	// changed, saving again repairs an agent that already sits in the wrong
	// seat.
	if getErr == nil {
		s.reseatOnEngineChange(r.Context(), principalFrom(r).OrgID, a, in.Runtime)
	}
	// Warned, never refused: a CLI can catch up — a new image, a catalogue
	// entry, a path on the host — and refusing here would force the ORDER to be
	// right rather than the outcome. What must not happen again is silence: the
	// engine was assigned, nothing said the binary was nowhere to be found, and
	// the answer arrived as the first failed task (#221).
	out := map[string]any{"ok": true}
	if s.Config != nil {
		origin := doctor.LookupEngineOrigin(r.Context(), *s.Config, s.Pool, in.Runtime)
		switch w := origin.AssignmentWarning(); {
		case w != "":
			out["warning"] = w
		case getErr == nil && origin.AuthSecret != "":
			// The artefact opens with a secret of this organisation (#289), and
			// this is the only side that can answer whether the agent has it: the
			// runner host cannot see the store, and the doctor deliberately does
			// not read it. Asked once, at the moment the engine is assigned, and
			// answered by naming the key — naming it is what setting it takes.
			_, err := s.Secrets.Resolve(r.Context(), a.OrgID, a.ID, origin.AuthSecret)
			if errors.Is(err, secrets.ErrNotFound) && origin.AuthSecretFallback != "" {
				// The name an older entry used still opens it (#664).
				_, err = s.Secrets.Resolve(r.Context(), a.OrgID, a.ID, origin.AuthSecretFallback)
			}
			if errors.Is(err, secrets.ErrNotFound) {
				out["warning"] = "the engine " + in.Runtime + " runs on a release whose artefact sits behind a login, which the secret " +
					origin.AuthSecret + " opens — and this agent has no such secret. Set it, or the runner cannot download the engine and the first task fails before the sandbox starts."
			}
		}
	}
	// An engine without resume carries an agent that finishes in one run, and
	// not one that waits for an answer: a parked task fails when the answer
	// comes back. Every agent can park, so this is said, not refused — refusing
	// would make the engine unusable (#450).
	if _, known := daemon.Describe(in.Runtime); known && !runtimes.CanCarryBlocking(in.Runtime) {
		msg := "the engine " + in.Runtime + " cannot resume a session: a task of this agent that waits for an answer fails when the answer comes back, instead of going on. Fine for work that finishes in one run."
		if prev, _ := out["warning"].(string); prev != "" {
			msg = prev + " " + msg
		}
		out["warning"] = msg
	}
	writeJSON(w, http.StatusOK, out)
}

// reseatOnEngineChange moves an agent onto a seat of its engine, if the one it
// has does not belong there. Best effort: an organisation without a seat for
// the new engine keeps an unassigned agent, which the interface already shows
// as missing capacity — better than an assignment that looks right and brokers
// the wrong token.
func (s *Server) reseatOnEngineChange(ctx context.Context, orgID uuid.UUID, a agents.Agent, engine string) {
	if s.Runtimes == nil {
		return
	}
	if a.RuntimeID != nil {
		seat, err := s.Runtimes.Get(ctx, orgID, *a.RuntimeID)
		if err == nil && seat.Engine == engine {
			return // the seat already belongs to this engine — leave the choice alone
		}
	}
	a.Runtime = engine
	s.attachDefaultRuntime(ctx, orgID, a)
}

// handleSetModel pins an agent's LLM (claude-opus-4-8, for example). An empty
// value resets it to the runtime default. Takes effect at the next task
// dispatch; the runtime reports the model actually used back through the cost
// event.
func (s *Server) handleSetModel(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Model string `json:"model"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "model missing")
		return
	}
	a, err := s.Registry.Get(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	model := strings.TrimSpace(in.Model)
	if msg := s.checkAgentModel(r.Context(), a, model); msg != "" {
		writeErr(w, http.StatusBadRequest, msg)
		return
	}
	if err := s.Registry.SetModel(r.Context(), id, model); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// checkModel validates a model id against the ENGINE the agent runs on, and
// returns the message for a 400 (empty = fine). The same rule as checkEffort,
// for the same reason: the ids belong to the runtime plugin, not to this layer.
//
// An engine that declares no ids accepts anything — in front of a single
// provider the model list is the provider's to publish and ours to pass
// through, and pinning it here would age badly. Empty always passes: it means
// "the engine's default", which for a declaring engine is the first id of its
// list and for the others is the runtime's own (spec/23).
func checkModel(runtime, model string) string {
	if daemon.AcceptsModel(runtime, model) {
		return ""
	}
	models := daemon.Models(runtime)
	if len(models) == 0 {
		// Unknown engine: fail-closed above, and the message says which knob is
		// actually broken rather than blaming the model.
		return "unknown runtime " + runtime + " — assign the agent to a known engine first"
	}
	return "model must be one of " + strings.Join(models, ", ") +
		" for the runtime " + runtime + " (or empty for its default, " + models[0] + ")"
}

// checkEffort validates a reasoning-effort level against the ENGINE the agent
// runs on, and returns the message for a 400 (empty = fine). The levels belong
// to the runtime plugin, not to this layer: `xhigh` is a Claude Code level, and
// storing it on an agent whose engine never reads it would be a setting that is
// configured, visible and without effect. Empty always passes — it means "the
// engine's own default".
func checkEffort(runtime, effort string) string {
	if daemon.AcceptsEffort(runtime, effort) {
		return ""
	}
	levels := daemon.EffortLevels(runtime)
	if len(levels) == 0 {
		return "runtime " + runtime + " has no reasoning-effort setting — leave effort empty"
	}
	return "effort must be one of " + strings.Join(levels, ", ") +
		" (or empty for the " + runtime + " default)"
}

func (s *Server) handleSetEffort(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Effort string `json:"effort"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "effort missing")
		return
	}
	a, err := s.Registry.Get(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	effort := strings.TrimSpace(in.Effort)
	if msg := s.checkAgentEffort(r.Context(), a, effort); msg != "" {
		writeErr(w, http.StatusBadRequest, msg)
		return
	}
	if err := s.Registry.SetEffort(r.Context(), id, effort); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

const independenceMsg = "independence must be one of ask, decide, carry (or empty: ask when in doubt)"

// handleSetIndependence sets how much the agent decides by itself (#1060). It
// changes a section of the prompt and nothing the control plane enforces.
func (s *Server) handleSetIndependence(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Independence *string `json:"independence"`
	}
	if err := readJSON(r, &in); err != nil || in.Independence == nil || !agents.ValidIndependence(*in.Independence) {
		writeErr(w, http.StatusBadRequest, independenceMsg)
		return
	}
	if err := s.Registry.SetIndependence(r.Context(), id, *in.Independence); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleSetRecordingLevel sets the agent override of the recording depth
// (spec/06). Empty = back to inheriting the org floor. Takes effect at the next
// action event; the effective level stays max(org floor, override).
func (s *Server) handleSetRecordingLevel(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Level string `json:"level"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "level missing")
		return
	}
	in.Level = strings.TrimSpace(in.Level)
	if in.Level != "" && !observability.ValidLevel(in.Level) {
		writeErr(w, http.StatusBadRequest, "level must be minimal|standard|full (or empty)")
		return
	}
	if err := s.Registry.SetRecordingLevel(r.Context(), id, in.Level); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleSetWarmSandbox toggles an agent's warm sandbox (opt-in). Takes effect
// from the next fall-asleep on — the sandbox then stays live (dev
// servers/caches).
func (s *Server) handleSetWarmSandbox(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Warm bool `json:"warm"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "warm missing")
		return
	}
	// Switching it off releases what is already parked. Otherwise the setting
	// says one thing and the host does another until the idle TTL runs out —
	// and a host with a warm sandbox cannot be updated at all.
	if !in.Warm && s.Orch != nil {
		defer s.Orch.DropWarm(id)
	}
	if err := s.Registry.SetWarmSandbox(r.Context(), id, in.Warm); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true, "warm_sandbox": in.Warm})
}

// handleSetSandboxImage sets an agent's workplace: a profile name (`base`,
// `dev`) or an image reference of its own; empty = the instance default.
// Takes effect at the next cold start.
//
// The value is not validated against a list of profiles. That is deliberate:
// the third row of the profile table is "org-owned: anything" (spec/16), and a
// check here would have to know every image an organisation builds for itself.
// A wrong value fails loudly at the next wake, with the image named.
func (s *Server) handleSetSandboxImage(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Image string `json:"sandbox_image"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "sandbox_image missing")
		return
	}
	if err := s.Registry.SetSandboxImage(r.Context(), id, in.Image); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "sandbox_image": strings.TrimSpace(in.Image)})
}

// handleSetRunnerTags sets the capabilities an agent needs of its host
// (spec/16). Empty = any runner of the organisation, which is the normal case.
func (s *Server) handleSetRunnerTags(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Tags []string `json:"runner_tags"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "runner_tags missing")
		return
	}
	if err := s.Registry.SetRunnerTags(r.Context(), id, in.Tags); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "runner_tags": in.Tags})
}

// handleSetServices sets what runs beside an agent's sandbox (spec/16): a
// database, a queue — the half of a workplace an image cannot carry.
//
// Unlike the workplace image this IS validated against rules, and the
// difference is not an inconsistency: an image reference is a string docker
// either resolves or does not, while a service name becomes a host name on a
// segment and a container name on a shared runner. A wrong image fails loudly
// at the next wake with the image named; a wrong service name would fail as a
// resolver returning something else.
func (s *Server) handleSetServices(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Services []sandbox.Service `json:"services"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "services missing")
		return
	}
	clean, err := sandbox.ValidateServices(in.Services)
	if err != nil {
		// The declaration's own error, not a generic one: it names the service
		// and what is wrong with it, and it is written for whoever typed it.
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	// The allowlist. Checked here so the refusal reaches whoever is typing,
	// with the pattern that would let it through — the same check runs again at
	// the next wake, where it is the last gate before a container exists.
	if s.OrgWorkplaces != nil {
		if err := s.OrgWorkplaces.CheckServices(r.Context(), principalFrom(r).OrgID, clean); err != nil {
			writeErr(w, http.StatusForbidden, err.Error())
			return
		}
	}
	if err := s.Registry.SetServices(r.Context(), id, clean); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "services": clean})
}

// handleOrgRecording reads (GET) and sets (PATCH) the org floor of the
// recording depth — the org-wide minimum depth (security/compliance).
func (s *Server) handleGetOrgRecording(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	level, err := s.Obs.OrgRecordingLevel(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	tage, err := s.Obs.OrgRecordingRetention(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	// Both recording settings in one answer: the page that shows them asks once.
	writeJSON(w, http.StatusOK, map[string]any{"level": level, "retention_days": tage})
}

// handleSetOrgRecordingRetention sets how long the verbatim run is kept
// (spec/06). Days, 0 = forever. Only the transcript expires — what an action,
// an approval or a credential request recorded stays, which is why this sits
// under the security roles like the depth beside it and not under manage.
func (s *Server) handleSetOrgRecordingRetention(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Days int `json:"retention_days"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "retention_days missing")
		return
	}
	if err := s.Obs.SetOrgRecordingRetention(r.Context(), p.OrgID, in.Days); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleSetRecordingRetention sets an agent's override; null = back to
// inheriting the organisation. The value only ever EXTENDS what the
// organisation keeps — a smaller number is stored and simply has no effect,
// see agents.SetRecordingRetention.
func (s *Server) handleSetRecordingRetention(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Days *int `json:"retention_days"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "retention_days missing")
		return
	}
	if err := s.Registry.SetRecordingRetention(r.Context(), id, in.Days); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleSetOrgRecording(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Level string `json:"level"`
	}
	if err := readJSON(r, &in); err != nil || !observability.ValidLevel(strings.TrimSpace(in.Level)) {
		writeErr(w, http.StatusBadRequest, "level must be minimal|standard|full")
		return
	}
	if err := s.Obs.SetOrgRecordingLevel(r.Context(), p.OrgID, strings.TrimSpace(in.Level)); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleSetMaxTurns sets the turn limit per runtime run (runaway guard).
// 0 resets it to the orchestrator default. Takes effect at the next task
// dispatch.
func (s *Server) handleSetMaxTurns(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		MaxTurns int `json:"max_turns"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "max_turns missing")
		return
	}
	if in.MaxTurns < 0 {
		writeErr(w, http.StatusBadRequest, "max_turns must not be negative")
		return
	}
	if err := s.Registry.SetMaxTurns(r.Context(), id, in.MaxTurns); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// --- Recording, Cost, Memory (M6/M7) ---

func (s *Server) handleRecording(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	// A task_id that cannot be read is refused rather than dropped. Dropping it
	// left taskID nil, nil means "no filter", and the caller then got the
	// agent's WHOLE recording instead of the one run it named — the one failure
	// mode a filter must not have, since too few would at least be visible. The
	// egress log, which takes the same kind of query filter, already refuses.
	var taskID *uuid.UUID
	if t := r.URL.Query().Get("task_id"); t != "" {
		tid, err := uuid.Parse(t)
		if err != nil {
			writeErr(w, http.StatusBadRequest, "invalid task_id")
			return
		}
		taskID = &tid
	}
	// ?after= is the other way round and stays so: an unreadable cursor yields
	// 0, which means "from the beginning" — the honest reading of an absent
	// one, and the live view polls with it.
	after, _ := strconv.ParseInt(r.URL.Query().Get("after"), 10, 64)
	events, err := s.Obs.Events(r.Context(), id, taskID, after, 500)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, events)
}

// handleRecordingBlob returns a recording artifact (screenshot), org-scoped.
func (s *Server) handleRecordingBlob(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	id, err := uuid.Parse(r.PathValue("id"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	mime, data, err := s.Obs.GetBlob(r.Context(), p.OrgID, id)
	if err != nil {
		mapErr(w, err)
		return
	}
	if mime == "" {
		mime = "application/octet-stream"
	}
	w.Header().Set("Content-Type", mime)
	w.Header().Set("Cache-Control", "private, max-age=86400, immutable")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(data)
}

func (s *Server) handleCost(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	c, err := s.Obs.CostByAgent(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, c)
}

// costWindow reads bucket + days from the query and forms (bucket, since) out
// of them. Defaults: daily buckets over the last 30 days; days is capped at 365.
func costWindow(r *http.Request) (string, time.Time) {
	bucket := r.URL.Query().Get("bucket")
	days := 30
	if d, err := strconv.Atoi(r.URL.Query().Get("days")); err == nil && d > 0 {
		days = d
	}
	if days > 365 {
		days = 365
	}
	return bucket, time.Now().AddDate(0, 0, -days)
}

// handleCostSeries returns an agent's cost time series for the chart.
func (s *Server) handleCostSeries(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	bucket, since := costWindow(r)
	series, err := s.Obs.CostSeriesByAgent(r.Context(), id, bucket, since)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, series)
}

// handleOrgCost returns the org-wide cost report (totals, time series,
// per agent, per model) for the cost/token chart.
func (s *Server) handleOrgCost(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	bucket, since := costWindow(r)
	rep, err := s.Obs.OrgCostReport(r.Context(), p.OrgID, bucket, since)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, rep)
}

// handleOrgRunCosts ranks the organization's runs by cost — the answer to
// "which run burned the money", which the aggregates cannot give. ?limit=
// caps the list, ?days= the window.
func (s *Server) handleOrgRunCosts(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	_, since := costWindow(r)
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	runs, err := s.Obs.RunCosts(r.Context(), p.OrgID, nil, since, limit)
	if err != nil {
		mapErr(w, err)
		return
	}
	lv, ok := s.visibleLevels(w, r)
	if !ok {
		return
	}
	writeJSON(w, http.StatusOK, keepVisible(lv, access.Meta, runs, func(c observability.RunCost) uuid.UUID { return c.AgentID }))
}

// handleAgentRunCosts is the same list for a single agent.
func (s *Server) handleAgentRunCosts(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	_, since := costWindow(r)
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	runs, err := s.Obs.RunCosts(r.Context(), p.OrgID, &id, since, limit)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, runs)
}

func (s *Server) handleMemories(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	// With ?q= the endpoint returns the semantic vector search (spec/05,
	// pgvector) instead of the most recent pages — the same view the agent gets
	// in the triage step. Without q: the latest pages for the index.
	var entries []memory.Entry
	if q := strings.TrimSpace(r.URL.Query().Get("q")); q != "" {
		entries, err = s.Memory.Query(r.Context(), id, q, 20)
	} else {
		entries, err = s.Memory.List(r.Context(), id, 50)
	}
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, entries)
}

// handleCreateMemory creates wiki knowledge by hand (onboarding, corrections) —
// the counterpart to the automatic ingest in the done step. With title (and
// optionally slug) a named page comes about; with content alone the insight is
// routed into the fitting page (spec/05).
func (s *Server) handleCreateMemory(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Content string   `json:"content"`
		Title   string   `json:"title"`
		Slug    string   `json:"slug"`
		Type    string   `json:"type"`
		Tags    []string `json:"tags"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	if memory.IsNoise(in.Content) {
		writeErr(w, http.StatusBadRequest, "no usable content")
		return
	}
	if _, err := s.Registry.Get(r.Context(), id); err != nil {
		mapErr(w, err)
		return
	}
	p := principalFrom(r)
	if strings.TrimSpace(in.Title) != "" || strings.TrimSpace(in.Slug) != "" {
		slug := in.Slug
		if slug == "" {
			slug = in.Title
		}
		if _, err := s.Memory.Write(r.Context(), id, memory.PageInput{
			Slug: slug, Title: in.Title, Body: in.Content,
			Source: "manual", Type: in.Type, Tags: in.Tags,
		}); err != nil {
			if errors.Is(err, memory.ErrNoContent) {
				writeErr(w, http.StatusBadRequest, "no usable content")
				return
			}
			mapErr(w, err)
			return
		}
	} else if err := s.Memory.Ingest(r.Context(), id, in.Content,
		map[string]string{"source": "manual", "by": p.Email}); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]bool{"ok": true})
}

func (s *Server) handleUpdateMemory(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in struct {
		Content string `json:"content"`
		Title   string `json:"title"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	if err := s.Memory.UpdatePage(r.Context(), id, in.Title, in.Content); err != nil {
		if errors.Is(err, memory.ErrNoContent) {
			writeErr(w, http.StatusBadRequest, "no usable content")
			return
		}
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleDeleteMemory(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Memory.Delete(r.Context(), id); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleWikiHealth returns the quality findings of a wiki (spec/05): orphaned
// pages, dead links, missing types, diary titles, suspected duplicates and
// stubs. Purely reading — nothing is changed automatically.
func (s *Server) handleWikiHealth(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if _, err := s.Registry.Get(r.Context(), id); err != nil {
		mapErr(w, err)
		return
	}
	h, err := s.Memory.CheckHealth(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, h)
}

// handleWikiLog returns the chronological wiki log (log.md, spec/05) —
// transparency about ingests, edits, merges and deletions.
func (s *Server) handleWikiLog(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	entries, err := s.Memory.Log(r.Context(), id, limit)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, entries)
}

// handleWikiConsolidate kicks off the consolidation pass for an agent by hand
// (spec/05) and reports the number of merges.
func (s *Server) handleWikiConsolidate(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if _, err := s.Registry.Get(r.Context(), id); err != nil {
		mapErr(w, err)
		return
	}
	merged, err := s.Memory.Consolidate(r.Context(), id)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]int{"merged": merged})
}

// --- Approvals (M6) ---

func (s *Server) handleListApprovals(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	list, err := s.Obs.ListApprovals(r.Context(), p.OrgID, r.URL.Query().Get("status"))
	if err != nil {
		mapErr(w, err)
		return
	}
	lv, ok := s.visibleLevels(w, r)
	if !ok {
		return
	}
	// Approvals are decided by who may give the agent work; security decides
	// across all agents and sees them all.
	need := access.Work
	if p.Role == identity.RoleSecurity || p.Role == identity.RoleOrgAdmin {
		need = access.Meta
	}
	writeJSON(w, http.StatusOK, keepVisible(lv, need, list, func(a observability.Approval) uuid.UUID { return a.AgentID }))
}

func (s *Server) handleDecideApproval(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	var in struct {
		Approve *bool `json:"approve"`
		// Text: the reviewer rewrote the agent's text and approves THAT.
		//
		// Two things at once, and the second is why it is here. The gate was
		// yes-or-no, so a reviewer who disliked one sentence had to refuse and
		// send the agent back to guess. And the pair that falls out of an edit —
		// the agent's version beside the person's — is the strongest material a
		// voice can collect (spec/24): a rule describes the hand, a pair shows
		// it. Both halves are already on the screen at that moment.
		Text string `json:"text"`
	}
	if err := readJSON(r, &in); err != nil {
		writeErr(w, http.StatusBadRequest, "invalid request")
		return
	}
	// Required field: a missing approve must not silently pass as a rejection —
	// the decision has to be explicit.
	if in.Approve == nil {
		writeErr(w, http.StatusBadRequest, "field approve (true|false) missing")
		return
	}
	if err := s.mayDecide(r.Context(), p, id); err != nil {
		var no refusal
		if errors.As(err, &no) {
			writeErr(w, no.status, no.why)
			return
		}
		mapErr(w, err)
		return
	}
	appr, err := s.Obs.DecideApproval(r.Context(), p.OrgID, id, *in.Approve, &p.ID)
	if err != nil {
		mapErr(w, err)
		return
	}
	// A rewrite belongs to an approval, not to a refusal: what is denied does
	// not go out, so there is nothing to correct.
	corrected := ""
	if *in.Approve {
		if before := approvalText(appr); before != "" {
			if after := strings.TrimSpace(in.Text); after != "" && after != before {
				corrected = after
				s.noteCorrection(r.Context(), appr, before, after, p.ID.String())
				// The approval holds for the parameters a human saw; the
				// reviewer just changed them, so it moves to the new text
				// the agent is told to send (#700).
				if err := s.Orch.RebindCorrected(r.Context(), appr, before, after); err != nil {
					s.Log.Warn("approval: binding not moved to the corrected text", "approval", appr.ID, "err", err)
				}
			}
		}
	}
	// The decision wakes the blocked task (wake-on-correlation), and carries the
	// corrected text where there is one — the agent performs the action itself,
	// so it has to be told what to perform it with.
	s.Orch.OnApprovalDecidedWithText(r.Context(), appr, corrected)
	writeJSON(w, http.StatusOK, appr)
}

// refusal is a no with its status and its reason.
type refusal struct {
	status int
	why    string
}

func (r refusal) Error() string { return r.why }

// mayDecide is nil where the seat decides this approval, and a refusal where
// it does not — for every way a decision reaches covey.
func (s *Server) mayDecide(ctx context.Context, p identity.Principal, id uuid.UUID) error {
	if p.Role == identity.RoleSecurity {
		return nil
	}
	pending, err := s.Obs.GetApproval(ctx, p.OrgID, id)
	if err != nil {
		return err
	}
	// An approval for a change whose own route is org_admin/security only
	// (an egress host, a target system switched on) is decided by those
	// roles too. The route is open to the manage roles, and without this the
	// seat the direct route refuses could approve its agent's request instead
	// (spec/06).
	if p.Role != identity.RoleOrgAdmin && orchestrator.SecurityOwnedApproval(pending.Action) {
		return refusal{http.StatusForbidden, pending.Action + " changes what only org_admin or security may change — only they may decide it"}
	}
	// Under the scoped access model the decision follows the agent (FR-004):
	// who may give it work decides its approvals; security decides them all.
	acc, m, err := s.accessStore().For(ctx, p.OrgID, p.ID, p.Role, pending.AgentID)
	if err != nil {
		return err
	}
	switch {
	case m == access.ModelScoped && acc.Level < access.Meta:
		return refusal{http.StatusNotFound, "not found"}
	case mayDecideApproval(m, p.Role, acc, pending.Origin):
		return nil
	case m == access.ModelOpen:
		return refusal{http.StatusForbidden, "only org_admin, agent_owner and security decide approvals"}
	case pending.Origin == observability.OriginWork:
		return refusal{http.StatusForbidden, "only who may give this agent work decides its approvals"}
	}
	return refusal{http.StatusForbidden, "a guard rail asked for this approval: security or the agent's owner decides it"}
}

// --- Guard-Rails (M6) ---

func (s *Server) handleListGuardrails(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	rules, err := s.Rails.List(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, rules)
}

func (s *Server) handleCreateGuardrail(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		ScopeLevel string          `json:"scope_level"`
		AgentID    *uuid.UUID      `json:"agent_id"`
		RuleType   string          `json:"rule_type"`
		Pattern    string          `json:"pattern"`
		Params     json.RawMessage `json:"params"`
	}
	if err := readJSON(r, &in); err != nil || in.RuleType == "" {
		writeErr(w, http.StatusBadRequest, "rule_type is required")
		return
	}
	if in.ScopeLevel == "" {
		in.ScopeLevel = "global"
	}
	// Budget caps apply per scope, not per action — without a pattern, to all.
	in.Pattern = strings.TrimSpace(in.Pattern)
	if in.RuleType == guardrails.RuleBudgetLimit && in.Pattern == "" {
		in.Pattern = "*"
	}
	draft := guardrails.Rule{
		OrgID: p.OrgID, ScopeLevel: in.ScopeLevel, AgentID: in.AgentID,
		RuleType: in.RuleType, Pattern: in.Pattern, Params: in.Params, Enabled: true,
	}
	if len(draft.Params) == 0 {
		draft.Params = json.RawMessage(`{}`)
	}
	if err := guardrails.Validate(draft); err != nil {
		writeErr(w, http.StatusBadRequest, err.Error())
		return
	}
	rule, err := s.Rails.Create(r.Context(), draft)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, rule)
}

func (s *Server) handleDeleteGuardrail(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	if err := s.Rails.Delete(r.Context(), p.OrgID, id); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handleUpdateGuardrail arms a rule or pauses it (enabled).
func (s *Server) handleUpdateGuardrail(w http.ResponseWriter, r *http.Request) {
	id, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	p := principalFrom(r)
	var in struct {
		Enabled *bool `json:"enabled"`
	}
	if err := readJSON(r, &in); err != nil || in.Enabled == nil {
		writeErr(w, http.StatusBadRequest, "field enabled (true|false) missing")
		return
	}
	rule, err := s.Rails.SetEnabled(r.Context(), p.OrgID, id, *in.Enabled)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, rule)
}

// handleTestGuardrail is the rule tester: it evaluates a subject (system or
// system:action) against the current rules without running anything — that way
// a policy can be verified before it is armed.
func (s *Server) handleTestGuardrail(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in struct {
		Subject string     `json:"subject"`
		AgentID *uuid.UUID `json:"agent_id"`
	}
	if err := readJSON(r, &in); err != nil || strings.TrimSpace(in.Subject) == "" {
		writeErr(w, http.StatusBadRequest, "field subject is required")
		return
	}
	rules, err := s.Rails.List(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	agentID := uuid.Nil
	if in.AgentID != nil {
		agentID = *in.AgentID
	}
	verdict := guardrails.Evaluate(rules, agentID, strings.TrimSpace(in.Subject))
	out := map[string]any{
		"subject":  strings.TrimSpace(in.Subject),
		"decision": verdict.Decision,
	}
	if verdict.Rule != nil {
		out["rule"] = verdict.Rule
	}
	if limit := guardrails.BudgetLimit(rules, agentID); limit > 0 {
		out["budget_limit_usd"] = limit
	}
	writeJSON(w, http.StatusOK, out)
}

// handleGuardrailEvents returns the most recently triggered guard-rails org-wide.
func (s *Server) handleGuardrailEvents(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	events, err := s.Obs.OrgEventsByKind(r.Context(), p.OrgID, observability.KindGuardrail, limit)
	if err != nil {
		mapErr(w, err)
		return
	}
	lv, ok := s.visibleLevels(w, r)
	if !ok {
		return
	}
	writeJSON(w, http.StatusOK, keepVisible(lv, access.Meta, events, func(e observability.RecordingEvent) uuid.UUID { return e.AgentID }))
}

// --- Secrets (write-only API) ---

func (s *Server) handleListSecrets(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	previews, err := s.Secrets.Previews(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	if previews == nil {
		previews = []secrets.KeyPreview{}
	}
	writeJSON(w, http.StatusOK, previews)
}

func (s *Server) handlePutSecret(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	key := r.PathValue("key")
	var in struct {
		Value     string `json:"value"`
		Sensitive bool   `json:"sensitive"`
	}
	if err := readJSON(r, &in); err != nil || key == "" || strings.TrimSpace(in.Value) == "" {
		// Only whitespace is no value: trimmed at use, it is empty, and an
		// agent-scoped one would shadow the organisation's secret (#442).
		writeErr(w, http.StatusBadRequest, "value missing")
		return
	}
	if err := s.Secrets.Put(r.Context(), p.OrgID, key, in.Value); err != nil {
		mapErr(w, err)
		return
	}
	if in.Sensitive {
		if err := s.Secrets.MarkSensitive(r.Context(), p.OrgID, key); err != nil {
			mapErr(w, err)
			return
		}
	}
	// An LLM credential goes straight onto its engine's workplace — so that the
	// simple setup stays two steps (deposit, create agent) and not four.
	s.syncDefaultRuntime(r.Context(), p.OrgID, key)
	// Check known credentials live right away — a dead token should stand out
	// here, not first at the 401 inside the sandbox.
	check := checkCredential(r.Context(), key, in.Value)
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "check": check})
}

func (s *Server) handleDeleteSecret(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	if err := s.Secrets.Delete(r.Context(), p.OrgID, r.PathValue("key")); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handlePatchSecret marks an org secret as sensitive. Deliberately one-way:
// sensitive=false is refused — lifting the protection would mean disclosing the
// value after all. Back only by deleting and creating it anew.
// secretPatch is what PATCH may change about a secret: its protection (one
// way), and the date a person knows it runs out. expires_at is RFC 3339 or a
// plain date; null or "" clears it. Both may come together; at least one has
// to.
type secretPatch struct {
	Sensitive *bool   `json:"sensitive"`
	ExpiresAt *string `json:"expires_at"`
	hasExpiry bool
}

func (in *secretPatch) UnmarshalJSON(data []byte) error {
	type plain secretPatch
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	_, in.hasExpiry = raw["expires_at"]
	return json.Unmarshal(data, (*plain)(in))
}

// expiry reads the date: nil for "clear", an error for a date nobody can mean.
func (in *secretPatch) expiry() (*time.Time, error) {
	if in.ExpiresAt == nil || strings.TrimSpace(*in.ExpiresAt) == "" {
		return nil, nil
	}
	v := strings.TrimSpace(*in.ExpiresAt)
	for _, layout := range []string{time.RFC3339, "2006-01-02"} {
		if t, err := time.Parse(layout, v); err == nil {
			return &t, nil
		}
	}
	return nil, errors.New("expires_at: " + strconv.Quote(v) + " is neither a date (2026-09-30) nor a timestamp")
}

func (s *Server) handlePatchSecret(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	var in secretPatch
	if err := readJSON(r, &in); err != nil || (in.Sensitive == nil && !in.hasExpiry) {
		writeErr(w, http.StatusBadRequest, "sensitive or expires_at missing")
		return
	}
	if in.Sensitive != nil && !*in.Sensitive {
		writeErr(w, http.StatusConflict, "once marked sensitive a secret stays protected — delete it and create it anew")
		return
	}
	key := r.PathValue("key")
	if in.hasExpiry {
		at, err := in.expiry()
		if err != nil {
			writeErr(w, http.StatusBadRequest, err.Error())
			return
		}
		if err := s.Secrets.SetExpiry(r.Context(), secrets.Ref{OrgID: p.OrgID, Key: key}, at); err != nil {
			mapErr(w, err)
			return
		}
	}
	if in.Sensitive != nil {
		if err := s.Secrets.MarkSensitive(r.Context(), p.OrgID, key); err != nil {
			mapErr(w, err)
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// handlePatchAgentSecret — like handlePatchSecret, for agent-owned secrets.
func (s *Server) handlePatchAgentSecret(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	agentID, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	var in secretPatch
	if err := readJSON(r, &in); err != nil || (in.Sensitive == nil && !in.hasExpiry) {
		writeErr(w, http.StatusBadRequest, "sensitive or expires_at missing")
		return
	}
	if in.Sensitive != nil && !*in.Sensitive {
		writeErr(w, http.StatusConflict, "once marked sensitive a secret stays protected — delete it and create it anew")
		return
	}
	key := r.PathValue("key")
	if in.hasExpiry {
		at, err := in.expiry()
		if err != nil {
			writeErr(w, http.StatusBadRequest, err.Error())
			return
		}
		if err := s.Secrets.SetExpiry(r.Context(), secrets.Ref{OrgID: p.OrgID, AgentID: &agentID, Key: key}, at); err != nil {
			mapErr(w, err)
			return
		}
	}
	if in.Sensitive != nil {
		if err := s.Secrets.MarkAgentSensitive(r.Context(), p.OrgID, agentID, key); err != nil {
			mapErr(w, err)
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// --- Secrets with agent scope: explicit assignments + agent-owned secrets ---

func (s *Server) handleAssignSecret(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	agentID, err := uuid.Parse(r.PathValue("agentID"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid agent id")
		return
	}
	if err := s.Secrets.Assign(r.Context(), p.OrgID, r.PathValue("key"), agentID); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleUnassignSecret(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	agentID, err := uuid.Parse(r.PathValue("agentID"))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid agent id")
		return
	}
	if err := s.Secrets.Unassign(r.Context(), p.OrgID, r.PathValue("key"), agentID); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleListAgentSecrets(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	agentID, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	previews, err := s.Secrets.AgentPreviews(r.Context(), p.OrgID, agentID)
	if err != nil {
		mapErr(w, err)
		return
	}
	// The logins have a list of their own (#961).
	previews = slices.DeleteFunc(previews, func(p secrets.KeyPreview) bool { return secrets.IsSignIn(p.Key) })
	if previews == nil {
		previews = []secrets.KeyPreview{}
	}
	writeJSON(w, http.StatusOK, previews)
}

func (s *Server) handlePutAgentSecret(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	agentID, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	key := r.PathValue("key")
	var in struct {
		Value     string `json:"value"`
		Sensitive bool   `json:"sensitive"`
	}
	if err := readJSON(r, &in); err != nil || key == "" || strings.TrimSpace(in.Value) == "" {
		// Only whitespace is no value: trimmed at use, it is empty, and an
		// agent-scoped one would shadow the organisation's secret (#442).
		writeErr(w, http.StatusBadRequest, "value missing")
		return
	}
	if secrets.IsSignIn(key) {
		writeErr(w, http.StatusBadRequest, "logins and sessions are kept with the agent's logins")
		return
	}
	if err := s.Secrets.PutAgent(r.Context(), p.OrgID, agentID, key, in.Value); err != nil {
		mapErr(w, err)
		return
	}
	if in.Sensitive {
		if err := s.Secrets.MarkAgentSensitive(r.Context(), p.OrgID, agentID, key); err != nil {
			mapErr(w, err)
			return
		}
	}
	check := checkCredential(r.Context(), key, in.Value)
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "check": check})
}

func (s *Server) handleDeleteAgentSecret(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	agentID, err := parseID(r)
	if err != nil {
		writeErr(w, http.StatusBadRequest, "invalid id")
		return
	}
	if err := s.Secrets.DeleteAgent(r.Context(), p.OrgID, agentID, r.PathValue("key")); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

// --- Fleet (fleet-wide kill switch) ---

func (s *Server) handleFleetKill(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	if err := s.Orch.KillFleet(r.Context(), p.OrgID); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleFleetResume(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	if err := s.Orch.ResumeFleet(r.Context(), p.OrgID); err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func (s *Server) handleFleetStatus(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	killed, err := s.Registry.FleetKilled(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"fleet_killed": killed})
}
