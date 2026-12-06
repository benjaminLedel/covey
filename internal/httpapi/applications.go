package httpapi

// Applications: the drafts waiting for a human, as one list to decide from
// (#792). The web shows them on the dashboard, one by one; the app decides
// them where the person is, and several at once.
//
// Nothing here hires or rejects on its own terms. A hire runs through
// handleHire and a rejection through handleDeleteAgent — the very handlers
// behind POST /agents/{id}/hire and DELETE /agents/{id} — so that the batch
// cannot drift from the single click: the default seat, the idempotency, the
// wake-up and the roster event stay where they are.

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/audit"
	"covey/internal/orchestrator"
)

// application is one draft as the list reports it.
type application struct {
	ID             uuid.UUID                      `json:"id"`
	Slug           string                         `json:"slug"`
	DisplayName    string                         `json:"display_name"`
	JobTitle       string                         `json:"job_title,omitempty"`
	DepartmentID   *uuid.UUID                     `json:"department_id,omitempty"`
	DepartmentName string                         `json:"department_name,omitempty"`
	Runtime        string                         `json:"runtime"`
	BudgetUSD      float64                        `json:"budget_usd"`
	BudgetPeriod   string                         `json:"budget_period,omitempty"`
	CreatedAt      time.Time                      `json:"created_at"`
	DraftedBy      *draftOrigin                   `json:"drafted_by,omitempty"`
	Accesses       []orchestrator.AccessReadiness `json:"accesses"`
	// Ready: every access works as it stands. MissingSecrets names what is
	// not stored (names only), Unavailable the systems the organisation has
	// not switched on.
	Ready          bool     `json:"ready"`
	MissingSecrets []string `json:"missing_secrets"`
	Unavailable    []string `json:"unavailable_systems,omitempty"`
}

// draftOrigin is where a draft came from, when the platform recorded it: an
// agent (the People department) in a task, or the person who created it.
type draftOrigin struct {
	AgentID   *uuid.UUID `json:"agent_id,omitempty"`
	AgentName string     `json:"agent_name,omitempty"`
	TaskID    *uuid.UUID `json:"task_id,omitempty"`
	TaskTitle string     `json:"task_title,omitempty"`
	HumanName string     `json:"human_name,omitempty"`
}

// handleListApplications — GET /api/v1/applications: the organisation's
// drafts, oldest first, with what a person needs to decide each.
func (s *Server) handleListApplications(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	ctx := r.Context()
	all, err := s.Registry.List(ctx, p.OrgID)
	if err != nil {
		mapErr(w, err)
		return
	}
	names := map[uuid.UUID]string{}
	for _, a := range all {
		names[a.ID] = a.DisplayName
	}
	depts := map[uuid.UUID]string{}
	if s.Org != nil {
		if list, err := s.Org.ListDepartments(ctx, p.OrgID); err == nil {
			for _, d := range list {
				depts[d.ID] = d.Name
			}
		}
	}
	out := []application{}
	for _, a := range all {
		if !a.Draft() {
			continue
		}
		app, err := s.application(ctx, a, names, depts)
		if err != nil {
			mapErr(w, err)
			return
		}
		out = append(out, app)
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].CreatedAt.Before(out[j].CreatedAt) })
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) application(ctx context.Context, a agents.Agent, names map[uuid.UUID]string, depts map[uuid.UUID]string) (application, error) {
	app := application{
		ID: a.ID, Slug: a.Slug, DisplayName: a.DisplayName, JobTitle: a.JobTitle,
		DepartmentID: a.DepartmentID, Runtime: a.Runtime, BudgetUSD: a.BudgetUSD,
		BudgetPeriod: a.BudgetPeriod, CreatedAt: a.CreatedAt, MissingSecrets: []string{},
	}
	if a.DepartmentID != nil {
		app.DepartmentName = depts[*a.DepartmentID]
	}
	ready, err := s.readiness(ctx, a)
	if err != nil {
		return app, err
	}
	app.Accesses, app.Ready, app.MissingSecrets, app.Unavailable = ready.accesses, ready.ok, ready.missing, ready.unavailable
	if s.Orch != nil {
		if agentID, taskID, ok := s.Orch.DraftedBy(ctx, a.ID); ok {
			o := &draftOrigin{AgentID: &agentID, AgentName: names[agentID], TaskID: taskID}
			if taskID != nil && s.Backlog != nil {
				if t, err := s.Backlog.Get(ctx, *taskID); err == nil && t.OrgID == a.OrgID {
					o.TaskTitle = t.Title
				}
			}
			app.DraftedBy = o
		}
	}
	if app.DraftedBy == nil && a.OwnerID != nil && s.Org != nil {
		if h, err := s.Org.GetHuman(ctx, a.OrgID, *a.OwnerID); err == nil {
			app.DraftedBy = &draftOrigin{HumanName: h.DisplayName}
		}
	}
	return app, nil
}

type readiness struct {
	accesses    []orchestrator.AccessReadiness
	ok          bool
	missing     []string
	unavailable []string
}

// readiness says whether a draft's accesses would work today. Without an
// orchestrator (no secrets, no plugins known) nothing is claimed either way.
func (s *Server) readiness(ctx context.Context, a agents.Agent) (readiness, error) {
	out := readiness{ok: true, missing: []string{}, accesses: []orchestrator.AccessReadiness{}}
	if s.Orch == nil {
		return out, nil
	}
	accesses, err := s.Registry.Accesses(ctx, a.ID)
	if err != nil {
		return out, err
	}
	sort.Slice(accesses, func(i, j int) bool { return accesses[i].System < accesses[j].System })
	list, err := s.Orch.ApplicationReadiness(ctx, a, accesses)
	if err != nil {
		return out, err
	}
	out.accesses = list
	for _, acc := range list {
		if acc.Ready() {
			continue
		}
		out.ok = false
		if acc.Credentials == "not enabled" {
			out.unavailable = append(out.unavailable, acc.System)
		}
		out.missing = append(out.missing, acc.Missing...)
	}
	return out, nil
}

// applicationResult is one id's outcome in a batch.
type applicationResult struct {
	ID             string        `json:"id"`
	OK             bool          `json:"ok"`
	Error          string        `json:"error,omitempty"`
	MissingSecrets []string      `json:"missing_secrets,omitempty"`
	Agent          *agents.Agent `json:"agent,omitempty"`
}

// maxBatch bounds one batch: a person ticks a screenful, not a thousand.
const maxBatch = 100

func readBatch(w http.ResponseWriter, r *http.Request) ([]string, bool) {
	var in struct {
		IDs []string `json:"ids"`
	}
	if err := readJSON(r, &in); err != nil || len(in.IDs) == 0 {
		writeErr(w, http.StatusBadRequest, "ids is required")
		return nil, false
	}
	if len(in.IDs) > maxBatch {
		writeErr(w, http.StatusBadRequest, fmt.Sprintf("at most %d ids at once", maxBatch))
		return nil, false
	}
	return in.IDs, true
}

// batchAgent resolves one id of a batch inside the caller's organisation.
// Foreign and unknown read the same, as in agentScoped.
func (s *Server) batchAgent(r *http.Request, raw string) (agents.Agent, string) {
	id, err := uuid.Parse(strings.TrimSpace(raw))
	if err != nil {
		return agents.Agent{}, "invalid id"
	}
	a, err := s.Registry.Get(r.Context(), id)
	if err != nil || a.OrgID != principalFrom(r).OrgID {
		return agents.Agent{}, "agent not found"
	}
	return a, ""
}

// handleHireApplications — POST /api/v1/applications/hire {"ids": [...]}.
// Each id is hired as POST /agents/{id}/hire hires it; a draft whose
// accesses would not work is refused with what is missing. One failure does
// not stop the others: the answer lists every id's outcome.
func (s *Server) handleHireApplications(w http.ResponseWriter, r *http.Request) {
	ids, ok := readBatch(w, r)
	if !ok {
		return
	}
	results := make([]applicationResult, 0, len(ids))
	hired := 0
	for _, raw := range ids {
		res := applicationResult{ID: raw}
		a, msg := s.batchAgent(r, raw)
		if msg != "" {
			res.Error = msg
			results = append(results, res)
			continue
		}
		// Hiring somebody already hired stays a second click, as on the
		// single route — and is not held to today's credentials.
		if a.Draft() {
			ready, err := s.readiness(r.Context(), a)
			if err != nil {
				res.Error = "readiness could not be checked"
				results = append(results, res)
				continue
			}
			if !ready.ok {
				res.Error = notReadyError(ready)
				res.MissingSecrets = ready.missing
				results = append(results, res)
				continue
			}
		}
		status, body := s.perAgent(r, a, http.MethodPost, "/api/v1/agents/"+a.ID.String()+"/hire",
			s.roster(orchestrator.RosterHired, s.handleHire))
		if status < http.StatusMultipleChoices {
			var got agents.Agent
			if json.Unmarshal(body, &got) == nil {
				res.Agent = &got
			}
			res.OK = true
			hired++
		} else {
			res.Error = errorText(status, body)
		}
		results = append(results, res)
	}
	writeJSON(w, http.StatusOK, map[string]any{"results": results, "hired": hired, "failed": len(results) - hired})
}

// handleRejectApplications — POST /api/v1/applications/reject {"ids": [...]}.
// A rejection is the web's Reject: the draft is deleted through
// DELETE /agents/{id}. Only drafts — a colleague already hired is not an
// application, and a batch is no place to dismiss one.
func (s *Server) handleRejectApplications(w http.ResponseWriter, r *http.Request) {
	ids, ok := readBatch(w, r)
	if !ok {
		return
	}
	results := make([]applicationResult, 0, len(ids))
	rejected := 0
	for _, raw := range ids {
		res := applicationResult{ID: raw}
		a, msg := s.batchAgent(r, raw)
		switch {
		case msg != "":
			res.Error = msg
		case !a.Draft():
			res.Error = "agent is already hired"
		default:
			status, body := s.perAgent(r, a, http.MethodDelete, "/api/v1/agents/"+a.ID.String(),
				s.roster(orchestrator.RosterDeleted, s.handleDeleteAgent))
			if status < http.StatusMultipleChoices {
				res.OK = true
				rejected++
			} else {
				res.Error = errorText(status, body)
			}
		}
		results = append(results, res)
	}
	writeJSON(w, http.StatusOK, map[string]any{"results": results, "rejected": rejected, "failed": len(results) - rejected})
}

func notReadyError(r readiness) string {
	var parts []string
	if len(r.missing) > 0 {
		parts = append(parts, "missing credentials: "+strings.Join(r.missing, ", "))
	}
	if len(r.unavailable) > 0 {
		parts = append(parts, "systems not enabled: "+strings.Join(r.unavailable, ", "))
	}
	if len(parts) == 0 {
		return "not ready to be hired"
	}
	return strings.Join(parts, "; ")
}

func errorText(status int, body []byte) string {
	var e struct {
		Error string `json:"error"`
	}
	if json.Unmarshal(body, &e) == nil && e.Error != "" {
		return e.Error
	}
	return http.StatusText(status)
}

// perAgent runs one of the single-agent handlers for a in the batch's
// request, as agentScoped would hand it over: the agent in the context and
// its id as the route's {id}. Every run is put on the audit trail as the
// single route would have been — the batch's own entry says only that a
// batch ran, not whom it hired.
func (s *Server) perAgent(r *http.Request, a agents.Agent, method, path string, h http.HandlerFunc) (int, []byte) {
	req := r.Clone(context.WithValue(r.Context(), agentKey, a))
	req.Method = method
	req.URL.Path = path
	req.Body, req.ContentLength = http.NoBody, 0
	req.SetPathValue("id", a.ID.String())
	rec := &captured{header: http.Header{}, status: http.StatusOK}
	h(rec, req)
	if s.Audit != nil {
		p := principalFrom(r)
		actor := p.ID
		if err := s.Audit.Record(r.Context(), audit.Eintrag{
			OrgID: p.OrgID, ActorID: &actor, ActorEmail: p.Email, ActorRole: p.Role,
			Method: method, Path: path, Status: rec.status, ClientIP: s.clientIP(r),
		}); err != nil {
			s.Log.Error("audit entry not written — the trail has a gap",
				"method", method, "path", path, "actor", p.Email, "err", err)
		}
	}
	return rec.status, rec.body.Bytes()
}

// captured keeps a handler's answer for the batch to read.
type captured struct {
	header http.Header
	status int
	body   bytes.Buffer
	wrote  bool
}

func (c *captured) Header() http.Header { return c.header }

func (c *captured) WriteHeader(code int) {
	if !c.wrote {
		c.status, c.wrote = code, true
	}
}

func (c *captured) Write(b []byte) (int, error) {
	c.wrote = true
	return c.body.Write(b)
}
