package httpapi

// The inbox: everything that waits for the decision of a human.
//
// Two things landed here together that are different and need the same hand
// movement:
//
//   - The APPROVAL (spec/06). A guard rail tripped in the middle of an
//     action, the task stands `blocked`, the AGENT WAITS. Approving wakes
//     him, rejecting does too — only without the action.
//   - The OPEN POINT (spec/21). A review is finished, nothing blocks.
//     Accepting writes a config version, rejecting keeps the reason.
//
// What is merged is the VIEW, not the object: different roles (controlling
// may read approvals, work records not), different verbs, different
// urgency. That is why one query runs over both tables for the order, the
// filter and the paging — and the decision stays on the two endpoints that
// already had it.
//
// A third kind joined them (#797): the agent's QUESTION. A run ended
// `blocked` with a question for a person, the AGENT WAITS for an answer, and
// until then the question stood only in its thread. It is not a row of its
// own anywhere — it is the blocked task and the note of its last transition
// to `blocked` — so the query reads it from there. A task that is blocked
// because a guard rail asked for an approval is already in the list as that
// approval and does not come a second time. The answer stays on
// POST /tasks/{id}/reply, and the inbox lists only the questions the person
// may answer there (darfAntworten).
//
// The sort `urgent` is the reason this has to be one query and not two lists
// side by side: at the top stands what waits the longest, and a blocked task
// waits more expensively than a proposal.

import (
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/access"
	"covey/internal/agents"
	"covey/internal/identity"
	"covey/internal/observability"
)

// inboxEntry is one row of the list. The head is the same for both kinds so
// that sorting and paging can work over them; the kind-specific part hangs
// unchanged underneath — the surface knows both types anyway.
type inboxEntry struct {
	Type      string     `json:"type"` // approval | question | proposal | finding | issue | tool_request
	ID        uuid.UUID  `json:"id"`
	AgentID   uuid.UUID  `json:"agent_id"`
	AgentSlug string     `json:"agent_slug"`
	AgentName string     `json:"agent_name"`
	TaskID    *uuid.UUID `json:"task_id,omitempty"`
	Title     string     `json:"title"`
	Status    string     `json:"status"`
	Pending   bool       `json:"pending"`
	CreatedAt time.Time  `json:"created_at"`
	DecidedAt *time.Time `json:"decided_at,omitempty"`
	// CanDecide: whether this seat may decide the approval (FR-004), or
	// discard the task behind a question (#891) — answering one is open to
	// everybody who sees it. The interfaces offer the buttons by it instead of
	// guessing from the role. A pointer: false is an answer, absent means
	// neither of the two.
	CanDecide *bool `json:"can_decide,omitempty"`

	Approval *observability.Approval `json:"approval,omitempty"`
	Item     *improvementView        `json:"item,omitempty"`
	Question *inboxQuestion          `json:"question,omitempty"`
}

// inboxQuestion is the kind-specific part of a question (#797). The entry's
// id and task_id are both the task's id: the task is what is answered.
type inboxQuestion struct {
	TaskID    uuid.UUID `json:"task_id"`
	TaskTitle string    `json:"task_title"`
	Text      string    `json:"text"`
	AskedAt   time.Time `json:"asked_at"`
}

type inboxPage struct {
	Items []inboxEntry `json:"items"`
	// Total is all rows that the filters match (without limit/offset) — the
	// number from which "load more" knows whether there is anything left.
	Total int `json:"total"`
	// Pending counts the open rows under the same filters WITHOUT the status
	// filter: the counter at the navigation should not depend on what is
	// currently on screen.
	Pending int `json:"pending"`
}

// inboxSorts is the allowlist. Writing a sort from the query string straight
// into an ORDER BY would be the injection that you otherwise spend years
// not meeting.
var inboxSorts = map[string]string{
	// The default of the decision head: open before decided, approvals and
	// questions before everything else (an agent waits there), then the oldest
	// first — what has lain longest costs the most.
	"urgent": `ORDER BY (status <> 'pending'), (type NOT IN ('approval', 'question')), created_at ASC`,
	"newest": `ORDER BY created_at DESC`,
	"oldest": `ORDER BY created_at ASC`,
}

func (s *Server) handleInbox(w http.ResponseWriter, r *http.Request) {
	p := principalFrom(r)
	q := r.URL.Query()

	sortKey := strings.TrimSpace(q.Get("sort"))
	order, ok := inboxSorts[sortKey]
	if !ok {
		order = inboxSorts["urgent"]
	}
	typ := strings.TrimSpace(q.Get("type"))
	if typ != "" && typ != "approval" && typ != inboxQuestionType && typ != agents.KindProposal &&
		typ != agents.KindFinding && typ != agents.KindIssue {
		writeErr(w, http.StatusBadRequest, "unknown type "+typ)
		return
	}
	status := strings.TrimSpace(q.Get("status")) // "" | open | decided
	if status != "" && status != "open" && status != "decided" {
		writeErr(w, http.StatusBadRequest, "status has to be open or decided")
		return
	}
	limit := clampInt(q.Get("limit"), 20, 1, 200)
	offset := clampInt(q.Get("offset"), 0, 0, 100000)

	agentIDs, ok := s.inboxAgentFilter(w, r)
	if !ok {
		return
	}

	// Controlling does not see the work-record side (spec/21): a cost sheet
	// says what was spent, a proposal says how someone worked. The approvals
	// stay with him.
	seeItems := p.Role != identity.RoleControlling

	// The questions the person may answer: the rule of the reply route
	// (darfAntworten), as a condition the query can carry — the manage roles
	// answer every task, anybody else the tasks of a conversation they are an
	// active member of and those of the agents they supervise.
	//
	// Under the scoped access model (FR-004) the inbox holds only the agents
	// the person may give work to — $8 lists them, NULL under the open model —
	// and security sees every approval besides ($9). Work on the agent is
	// then what lets one answer its questions.
	lv, ok := s.visibleLevels(w, r)
	if !ok {
		return
	}
	answersAll := darfArbeitGeben(p.Role)
	var workIDs []uuid.UUID
	if !lv.All(access.Work) {
		workIDs = lv.IDs(access.Work)
		if workIDs == nil {
			workIDs = []uuid.UUID{}
		}
		answersAll = lv.Model == access.ModelScoped
	}
	args := []any{p.OrgID, seeItems, typ, status, agentIDs, answersAll, p.ID, workIDs,
		p.Role == identity.RoleSecurity || p.Role == identity.RoleOrgAdmin}
	const cte = `WITH entries AS (
		SELECT id, 'approval'::text AS type, agent_id, task_id, status,
		       requested_at AS created_at, decided_at, action AS title
		FROM approvals WHERE org_id=$1
		UNION ALL
		SELECT id, kind, agent_id, task_id, status, created_at, decided_at, title
		FROM improvement_items WHERE org_id=$1 AND $2
		UNION ALL
		SELECT t.id, 'question'::text, t.agent_id, t.id, 'pending'::text,
		       q.created_at, NULL::timestamptz, t.title
		FROM backlog_tasks t
		JOIN agents a ON a.id = t.agent_id AND NOT a.killed
		JOIN organizations o ON o.id = t.org_id AND NOT o.fleet_killed
		JOIN LATERAL (SELECT note, created_at FROM task_transitions
		               WHERE task_id = t.id AND to_state = 'blocked'
		               ORDER BY id DESC LIMIT 1) q ON true
		WHERE t.org_id=$1 AND t.state='blocked' AND t.archived_at IS NULL
		  AND trim(regexp_replace(coalesce(q.note, ''), '^blocked:', '')) <> ''
		  AND coalesce(t.correlation_key, '') NOT LIKE 'approval:%'
		  AND NOT EXISTS (SELECT 1 FROM approvals ap WHERE ap.task_id = t.id AND ap.status = 'pending')
		  AND ($6
		       OR a.supervisor_id = $7
		       OR EXISTS (SELECT 1 FROM conversation_members cm
		                   WHERE cm.conversation_id = t.conversation_id AND cm.member_kind = 'human'
		                     AND cm.member_id = $7 AND cm.left_at IS NULL))
	), gefiltert AS (
		SELECT * FROM entries
		WHERE ($3='' OR type=$3)
		  AND ($5::uuid[] IS NULL OR agent_id = ANY($5))
		  AND ($8::uuid[] IS NULL OR agent_id = ANY($8) OR ($9 AND type = 'approval'))
	)`

	var page inboxPage
	if err := s.Pool.QueryRow(r.Context(), cte+`
		SELECT count(*) FILTER (WHERE $4='' OR ($4='open') = (status='pending')),
		       count(*) FILTER (WHERE status='pending')
		FROM gefiltert`, args...).Scan(&page.Total, &page.Pending); err != nil {
		mapErr(w, err)
		return
	}

	rows, err := s.Pool.Query(r.Context(), fmt.Sprintf(`%s
		SELECT id, type, agent_id, task_id, status, created_at, decided_at, title
		FROM gefiltert
		WHERE ($4='' OR ($4='open') = (status='pending'))
		%s LIMIT %d OFFSET %d`, cte, order, limit, offset), args...)
	if err != nil {
		mapErr(w, err)
		return
	}
	defer rows.Close()
	page.Items = []inboxEntry{}
	for rows.Next() {
		var e inboxEntry
		if err := rows.Scan(&e.ID, &e.Type, &e.AgentID, &e.TaskID, &e.Status,
			&e.CreatedAt, &e.DecidedAt, &e.Title); err != nil {
			mapErr(w, err)
			return
		}
		e.Pending = e.Status == "pending"
		page.Items = append(page.Items, e)
	}
	if err := rows.Err(); err != nil {
		mapErr(w, err)
		return
	}

	s.hydrateInbox(r, page.Items)
	for i := range page.Items {
		if e := &page.Items[i]; e.Type == "approval" && e.Approval != nil {
			may := mayDecideApproval(lv.Model, p.Role, lv.Of(e.AgentID), e.Approval.Origin)
			e.CanDecide = &may
		} else if e.Type == inboxQuestionType {
			// The rule of POST /tasks/{id}/cancel.
			may := lv.Of(e.AgentID).Level >= access.Work
			e.CanDecide = &may
		}
	}
	writeJSON(w, http.StatusOK, page)
}

// inboxAgentFilter evaluates `agent` and `mine`. nil = no restriction; the
// empty (non-nil) list means "none" and returns nothing — the difference
// carries the view of the one who owns no agent.
func (s *Server) inboxAgentFilter(w http.ResponseWriter, r *http.Request) ([]uuid.UUID, bool) {
	p := principalFrom(r)
	q := r.URL.Query()
	if raw := strings.TrimSpace(q.Get("agent")); raw != "" {
		id, err := uuid.Parse(raw)
		if err != nil {
			writeErr(w, http.StatusBadRequest, "invalid agent id")
			return nil, false
		}
		// Foreign organisation: no information, not even that the agent
		// exists.
		a, err := s.Registry.Get(r.Context(), id)
		if err != nil || a.OrgID != p.OrgID {
			writeErr(w, http.StatusNotFound, "agent not found")
			return nil, false
		}
		return []uuid.UUID{id}, true
	}
	if q.Get("mine") != "1" {
		return nil, true
	}
	owned, err := s.Registry.List(r.Context(), p.OrgID)
	if err != nil {
		mapErr(w, err)
		return nil, false
	}
	ids := []uuid.UUID{}
	for _, a := range owned {
		if a.OwnerID != nil && *a.OwnerID == p.ID {
			ids = append(ids, a.ID)
		}
	}
	return ids, true
}

// hydrateInbox loads the kind-specific part for the rows of THIS page: one
// query per kind instead of one per row.
func (s *Server) hydrateInbox(r *http.Request, entries []inboxEntry) {
	ctx := r.Context()
	p := principalFrom(r)

	var approvalIDs, itemIDs, questionIDs []uuid.UUID
	for _, e := range entries {
		switch e.Type {
		case "approval":
			approvalIDs = append(approvalIDs, e.ID)
		case inboxQuestionType:
			questionIDs = append(questionIDs, e.ID)
		default:
			itemIDs = append(itemIDs, e.ID)
		}
	}
	questions := s.inboxQuestions(r, questionIDs)

	approvals := map[uuid.UUID]observability.Approval{}
	for _, id := range approvalIDs {
		// The store already knows the single query with an org check; with at
		// most 200 rows per page this is the smaller change than a second read
		// path beside it.
		if a, err := s.Obs.GetApproval(ctx, p.OrgID, id); err == nil {
			approvals[id] = a
		}
	}

	views := map[uuid.UUID]improvementView{}
	if len(itemIDs) > 0 {
		raw := make([]agents.ImprovementItem, 0, len(itemIDs))
		for _, id := range itemIDs {
			if it, err := s.Registry.GetImprovement(ctx, id); err == nil && it.OrgID == p.OrgID {
				raw = append(raw, it)
			}
		}
		for _, v := range s.improvementViews(r, raw) {
			views[v.ID] = v
		}
	}

	// The names of the colleagues, once per agent.
	names := map[uuid.UUID]agents.Agent{}
	for i := range entries {
		e := &entries[i]
		a, ok := names[e.AgentID]
		if !ok {
			if got, err := s.Registry.Get(ctx, e.AgentID); err == nil {
				a, names[e.AgentID] = got, got
			}
		}
		e.AgentSlug, e.AgentName = a.Slug, a.DisplayName
		if appr, ok := approvals[e.ID]; ok {
			cp := appr
			e.Approval = &cp
		}
		if v, ok := views[e.ID]; ok {
			cp := v
			e.Item = &cp
		}
		if q, ok := questions[e.ID]; ok {
			cp := q
			e.Question = &cp
		}
	}
}

// inboxQuestionType is the entry type of an agent's open question (#797).
const inboxQuestionType = "question"

// inboxQuestions reads the question of each blocked task on the page: the
// note of its latest transition to `blocked`, which carries it as
// "blocked: <question>" (backlog.Block). One query for the page.
func (s *Server) inboxQuestions(r *http.Request, taskIDs []uuid.UUID) map[uuid.UUID]inboxQuestion {
	out := map[uuid.UUID]inboxQuestion{}
	if len(taskIDs) == 0 {
		return out
	}
	rows, err := s.Pool.Query(r.Context(), `SELECT DISTINCT ON (t.id) t.id, t.title,
		       trim(regexp_replace(coalesce(tr.note, ''), '^blocked:', '')), tr.created_at
		  FROM backlog_tasks t
		  JOIN task_transitions tr ON tr.task_id = t.id AND tr.to_state = 'blocked'
		 WHERE t.id = ANY($1) AND t.org_id = $2
		 ORDER BY t.id, tr.id DESC`, taskIDs, principalFrom(r).OrgID)
	if err != nil {
		s.Log.Warn("inbox: the questions could not be read", "err", err)
		return out
	}
	defer rows.Close()
	for rows.Next() {
		var q inboxQuestion
		if err := rows.Scan(&q.TaskID, &q.TaskTitle, &q.Text, &q.AskedAt); err != nil {
			s.Log.Warn("inbox: a question could not be read", "err", err)
			return out
		}
		out[q.TaskID] = q
	}
	return out
}

func clampInt(raw string, fallback, min, max int) int {
	n, err := strconv.Atoi(strings.TrimSpace(raw))
	if err != nil {
		return fallback
	}
	if n < min {
		return min
	}
	if n > max {
		return max
	}
	return n
}
