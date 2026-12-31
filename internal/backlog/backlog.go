// Package backlog implements the backlog as a first-class Postgres object:
// state, priority, origin, history, correlation key (spec/03).
// The queue mechanics are SELECT … FOR UPDATE SKIP LOCKED + LISTEN/NOTIFY.
package backlog

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

const (
	StateOpen       = "open"
	StateInProgress = "in_progress"
	StateBlocked    = "blocked"
	StateDone       = "done"
	StateFailed     = "failed"
	StateCancelled  = "cancelled"
)

// NotifyChannel is the Postgres channel for wake events (payload: agent_id).
const NotifyChannel = "covey_wake"

// validTransitions encodes the state machine of a task.
var validTransitions = map[string][]string{
	StateOpen:       {StateInProgress, StateCancelled},
	StateInProgress: {StateBlocked, StateDone, StateFailed, StateOpen, StateCancelled},
	StateBlocked:    {StateOpen, StateCancelled}, // wake-on-correlation reopens it (with resume)
	StateFailed:     {StateOpen},                 // retry: reschedule manually
	StateCancelled:  {StateOpen},                 // resuming a discarded task
}

func transitionAllowed(from, to string) bool {
	for _, t := range validTransitions[from] {
		if t == to {
			return true
		}
	}
	return false
}

var (
	ErrNotFound          = errors.New("task not found")
	ErrInvalidTransition = errors.New("invalid state transition")
	// ErrStageContradictsState refuses a move into a default column that
	// claims a different lifecycle than the task has (see stageContradicts).
	ErrStageContradictsState = errors.New("stage contradicts the task's state")
)

type Task struct {
	ID               uuid.UUID  `json:"id"`
	OrgID            uuid.UUID  `json:"org_id"`
	AgentID          uuid.UUID  `json:"agent_id"`
	Title            string     `json:"title"`
	Body             string     `json:"body"`
	State            string     `json:"state"`
	Priority         int        `json:"priority"`
	Origin           string     `json:"origin"`
	CorrelationKey   *string    `json:"correlation_key,omitempty"`
	RuntimeSessionID *string    `json:"runtime_session_id,omitempty"`
	ResumeInput      *string    `json:"resume_input,omitempty"`
	Result           *string    `json:"result,omitempty"`
	Error            *string    `json:"error,omitempty"`
	StageID          *uuid.UUID `json:"stage_id,omitempty"`
	ParentTaskID     *uuid.UUID `json:"parent_task_id,omitempty"`
	ArchivedAt       *time.Time `json:"archived_at,omitempty"`
	// NotBefore: the task was put off and is not started earlier (#956).
	NotBefore *time.Time `json:"not_before,omitempty"`
	// DaemonRetries counts how often this task lost its sandbox connection in a
	// row (see ReopenAfterDaemonLoss). Any run that ends for a different reason
	// puts it back to zero — "in a row" is the whole point.
	DaemonRetries int       `json:"daemon_retries"`
	CreatedAt     time.Time `json:"created_at"`
	UpdatedAt     time.Time `json:"updated_at"`
	// ConversationID is where the task reports back (#440): set when a
	// conversation opened it, inherited by its continuations.
	ConversationID *uuid.UUID `json:"conversation_id,omitempty"`
	// ChatAnswer: the task is a chat message nobody triaged (#483). Its run
	// answers the message, and its result is posted into the conversation as
	// that answer rather than as a report. Inherited by its continuations.
	ChatAnswer bool `json:"chat_answer,omitempty"`
	// SaidInCall: the message the task came from was said aloud in a call
	// (#502). Its reply or result is heard as well as read, and carries a
	// spoken form beside the written one. Inherited by its continuations.
	SaidInCall bool `json:"said_in_call,omitempty"`
	// RequestedBy is the person who gave the task (#962), Requester their
	// name. Kept by everything that hangs off the task, colleagues' work
	// included. Nil: nobody in particular, and nobody is guessed.
	RequestedBy *uuid.UUID `json:"requested_by,omitempty"`
	Requester   *string    `json:"requester,omitempty"`
	// OthersSpoke: somebody else has told the agent something in it (Spoke).
	OthersSpoke bool `json:"-"`
	// SelfStarted: the agent began this by itself and the person has not said
	// anything in it yet (#986).
	SelfStarted bool `json:"self_started,omitempty"`
	// Redacted is never stored: the API sets it when it withheld the task's
	// text from a reader who may not read the conversation it came from
	// (spec/28, section 3). See Redact.
	Redacted bool `json:"redacted,omitempty"`
}

// RedactedTitle stands in the place of a withheld title, for a client that
// does not know the redacted flag.
const RedactedTitle = "Task from a conversation"

// Redact withholds what a task from a conversation carries of it: the title
// and body (the message and the conversation before it), the answer it was
// resumed with, its result and its error (the agent's reply). What stays is
// what the board needs to place the task — id, state, origin, stage, times.
func (t *Task) Redact() {
	t.Title = RedactedTitle
	t.Body = ""
	t.ResumeInput = nil
	t.Result = nil
	t.Error = nil
	t.Redacted = true
}

// Stage is a freely definable Kanban column of an agent (an overlay on top of
// the lifecycle state). Order via position, color optional (CSS token).
// CreatedBy distinguishes the origin: 'agent' columns ("invented" via
// set_stage) are cleaned up automatically as soon as they are empty.
type Stage struct {
	ID        uuid.UUID `json:"id"`
	AgentID   uuid.UUID `json:"agent_id"`
	Name      string    `json:"name"`
	Position  int       `json:"position"`
	Color     string    `json:"color"`
	CreatedBy string    `json:"created_by"`
	CreatedAt time.Time `json:"created_at"`
}

// Note is a proactive note on a task: interim results, findings, things tried —
// task-bound, in contrast to the memory (generally valid).
type Note struct {
	ID        uuid.UUID `json:"id"`
	TaskID    uuid.UUID `json:"task_id"`
	Author    string    `json:"author"`
	Content   string    `json:"content"`
	CreatedAt time.Time `json:"created_at"`
}

type Transition struct {
	FromState string    `json:"from_state"`
	ToState   string    `json:"to_state"`
	Note      string    `json:"note"`
	CreatedAt time.Time `json:"created_at"`
}

type Store struct {
	pool *pgxpool.Pool
	// OnComplete is called after a task has ended — done or failed. It exists
	// for the notification mails (#169), and it is a function field rather
	// than an import so that the backlog keeps knowing nothing about who is
	// told what.
	//
	// Five places in the orchestrator finish a task, and each of them would
	// have been a place to forget the call. The hook sits where they all pass
	// through. It runs synchronously, so it has to stay cheap, and its failure
	// is not the task's.
	OnComplete func(context.Context, Task)
}

func NewStore(pool *pgxpool.Pool) *Store { return &Store{pool: pool} }

const taskCols = `id, org_id, agent_id, title, body, state, priority, origin,
	correlation_key, runtime_session_id, resume_input, result, error, stage_id, parent_task_id,
	archived_at, daemon_retries, created_at, updated_at, conversation_id, chat_answer, said_in_call, not_before,
	requested_by, (SELECT COALESCE(NULLIF(h.display_name,''), h.email) FROM humans h WHERE h.id=requested_by), others_spoke, self_started`

// due is true of a task that is not put off (#956).
const due = `(not_before IS NULL OR not_before <= now())`

func scanTask(row pgx.Row) (Task, error) {
	var t Task
	err := row.Scan(&t.ID, &t.OrgID, &t.AgentID, &t.Title, &t.Body, &t.State, &t.Priority, &t.Origin,
		&t.CorrelationKey, &t.RuntimeSessionID, &t.ResumeInput, &t.Result, &t.Error, &t.StageID, &t.ParentTaskID,
		&t.ArchivedAt, &t.DaemonRetries, &t.CreatedAt, &t.UpdatedAt, &t.ConversationID, &t.ChatAnswer, &t.SaidInCall, &t.NotBefore,
		&t.RequestedBy, &t.Requester, &t.OthersSpoke, &t.SelfStarted)
	if errors.Is(err, pgx.ErrNoRows) {
		return t, ErrNotFound
	}
	return t, err
}

// Create creates a task and fires NOTIFY so that the dispatch loop wakes up.
func (s *Store) Create(ctx context.Context, orgID, agentID uuid.UUID, title, body, origin string, priority int) (Task, error) {
	return s.CreateIn(ctx, orgID, agentID, title, body, origin, priority, nil)
}

// CreateBy is Create for a task a person gave.
func (s *Store) CreateBy(ctx context.Context, orgID, agentID, by uuid.UUID, title, body, origin string, priority int) (Task, error) {
	return s.create(ctx, orgID, agentID, title, body, origin, priority, nil, false, false, nil, &by)
}

// CreateIn creates a task that reports back into a conversation (#440). The
// conversation is written with the row, not afterwards: a dispatcher that
// picks the task up at once must already see where it answers.
func (s *Store) CreateIn(ctx context.Context, orgID, agentID uuid.UUID, title, body, origin string, priority int, conversationID *uuid.UUID) (Task, error) {
	return s.create(ctx, orgID, agentID, title, body, origin, priority, conversationID, false, false, nil, nil)
}

// CreateFromMessage creates the task a message of a conversation becomes:
// as CreateIn, or — with chatAnswer — as CreateChatAnswer, and marked as
// said in a call when it was (#502), and put off until notBefore where the
// person asked for something later (#956). All of it is written with the row.
func (s *Store) CreateFromMessage(ctx context.Context, orgID, agentID uuid.UUID, title, body, origin string, conversationID uuid.UUID, chatAnswer, saidInCall bool, notBefore *time.Time, by *uuid.UUID) (Task, error) {
	return s.create(ctx, orgID, agentID, title, body, origin, 0, &conversationID, chatAnswer, saidInCall, notBefore, by)
}

// CreateChatAnswer creates the task a chat message becomes when nobody
// triaged it (#483): it reports into the conversation like CreateIn, and it
// is marked as an answer, so that its run is told to reply rather than to
// report and its result is posted as that reply. Marked in the same insert —
// a dispatcher that claims the task a moment later must already see it.
func (s *Store) CreateChatAnswer(ctx context.Context, orgID, agentID uuid.UUID, title, body, origin string, conversationID uuid.UUID) (Task, error) {
	return s.create(ctx, orgID, agentID, title, body, origin, 0, &conversationID, true, false, nil, nil)
}

func (s *Store) create(ctx context.Context, orgID, agentID uuid.UUID, title, body, origin string, priority int, conversationID *uuid.UUID, chatAnswer, saidInCall bool, notBefore *time.Time, by *uuid.UUID) (Task, error) {
	if priority == 0 {
		priority = 5
	}
	// A new task lands in the agent's first stage (if one is defined).
	row := s.pool.QueryRow(ctx, `INSERT INTO backlog_tasks (id, org_id, agent_id, title, body, origin, priority, stage_id, conversation_id, chat_answer, said_in_call, not_before, requested_by)
		VALUES ($1,$2,$3,$4,$5,$6,$7,
			(SELECT id FROM agent_stages WHERE agent_id=$3 ORDER BY position, created_at LIMIT 1), $8, $9, $10, $11, $12)
		RETURNING `+taskCols,
		uuid.New(), orgID, agentID, title, body, origin, priority, conversationID, chatAnswer, saidInCall, notBefore, by)
	t, err := scanTask(row)
	if err != nil {
		return t, err
	}
	s.notify(ctx, agentID)
	return t, nil
}

// ChildSpec describes a task that emerges from another one: the continuation of
// a run aborted at the turn limit, or a subtask the agent split off itself. An
// empty AgentID = the same agent as the originating task (delegation points it
// at a colleague).
//
// SessionID/ResumeInput are only set for a continuation: with them the runtime
// picks the aborted session back up instead of starting from scratch.
type ChildSpec struct {
	AgentID     uuid.UUID
	Title       string
	Body        string
	Origin      string
	Priority    int
	SessionID   string
	ResumeInput string
	// NotBefore puts the task off. A task that is put off is the same work
	// later, so it reports where its parent would have.
	NotBefore *time.Time
}

// CreateChild creates a task that hangs off an originating task. It inherits
// the organization and (by default) the agent from it — a task can therefore
// never fall out of the org of its parent task. Whom the work is for goes with
// it, to a colleague too (#962).
func (s *Store) CreateChild(ctx context.Context, parentID uuid.UUID, spec ChildSpec) (Task, error) {
	parent, err := s.Get(ctx, parentID)
	if err != nil {
		return Task{}, err
	}
	agentID := spec.AgentID
	if agentID == uuid.Nil {
		agentID = parent.AgentID
	}
	if spec.Priority == 0 {
		spec.Priority = 5
	}
	/* A continuation is the same work carried on (#440): it reports where its
	   parent would have. A subtask or a delegation is new work and reports
	   nowhere unless somebody gives it a conversation. */
	var conversationID *uuid.UUID
	chatAnswer, saidInCall := false, false
	carriedOn := strings.HasPrefix(spec.Origin, "continuation:")
	if (carriedOn || spec.NotBefore != nil) && agentID == parent.AgentID {
		conversationID = parent.ConversationID
		// Later it is news rather than the answer to a message, and nobody is
		// on the phone any more.
		chatAnswer = parent.ChatAnswer && carriedOn
		saidInCall = parent.SaidInCall && carriedOn
	}
	row := s.pool.QueryRow(ctx, `INSERT INTO backlog_tasks
		(id, org_id, agent_id, title, body, origin, priority, parent_task_id,
		 runtime_session_id, resume_input, stage_id, conversation_id, chat_answer, said_in_call, not_before, requested_by, others_spoke, self_started)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8, NULLIF($9,''), NULLIF($10,''),
			(SELECT id FROM agent_stages WHERE agent_id=$3 ORDER BY position, created_at LIMIT 1), $11, $12, $13, $14, $15, $16, $17)
		RETURNING `+taskCols,
		uuid.New(), parent.OrgID, agentID, spec.Title, spec.Body, spec.Origin, spec.Priority,
		parentID, spec.SessionID, spec.ResumeInput, conversationID, chatAnswer, saidInCall, spec.NotBefore, parent.RequestedBy, parent.OthersSpoke, parent.SelfStarted)
	t, err := scanTask(row)
	if err != nil {
		return t, err
	}
	s.notify(ctx, agentID)
	return t, nil
}

// AncestorsWithOrigin counts how many ancestors of a task (including the task
// itself) carry an origin with the given prefix. This carries the loop
// protection: a chain of continuations or subtasks must not grow endlessly, and
// the only reliable counter is the chain itself.
func (s *Store) AncestorsWithOrigin(ctx context.Context, id uuid.UUID, originPrefix string) (int, error) {
	var n int
	err := s.pool.QueryRow(ctx, `
		WITH RECURSIVE chain AS (
			SELECT id, parent_task_id, origin FROM backlog_tasks WHERE id=$1
			UNION ALL
			SELECT t.id, t.parent_task_id, t.origin
			FROM backlog_tasks t JOIN chain c ON t.id = c.parent_task_id
		)
		SELECT COUNT(*) FROM chain WHERE origin LIKE $2 || '%'`, id, originPrefix).Scan(&n)
	return n, err
}

// OpenQuestionsSQL is the FROM and WHERE of the questions agents wait on: tasks
// t blocked with a question q for a person, of agents that would go on. A task
// blocked by a pending approval is that approval and not a question.
const OpenQuestionsSQL = `FROM backlog_tasks t
		JOIN agents a ON a.id = t.agent_id AND NOT a.killed
		JOIN organizations o ON o.id = t.org_id AND NOT o.fleet_killed
		JOIN LATERAL (SELECT note, created_at FROM task_transitions
		               WHERE task_id = t.id AND to_state = 'blocked'
		               ORDER BY id DESC LIMIT 1) q ON true
		WHERE t.state='blocked' AND t.archived_at IS NULL
		  AND trim(regexp_replace(coalesce(q.note, ''), '^blocked:', '')) <> ''
		  AND coalesce(t.correlation_key, '') NOT LIKE 'approval:%'
		  AND NOT EXISTS (SELECT 1 FROM approvals ap WHERE ap.task_id = t.id AND ap.status = 'pending')`

// QuestionsSince counts the questions that stopped the agent's work until a
// person answered. A wait an event ended (an approval, a customer's reply) and
// one for a pending approval are not questions.
func (s *Store) QuestionsSince(ctx context.Context, agentID uuid.UUID, since time.Time) (int, error) {
	var n int
	err := s.pool.QueryRow(ctx, `SELECT count(*)
		FROM backlog_tasks t JOIN task_transitions q ON q.task_id = t.id AND q.to_state = 'blocked'
		LEFT JOIN LATERAL (SELECT note FROM task_transitions z
		                    WHERE z.task_id = t.id AND z.id > q.id ORDER BY z.id LIMIT 1) nx ON true
		WHERE t.agent_id = $1 AND q.created_at >= $2
		  AND trim(regexp_replace(coalesce(q.note, ''), '^blocked:', '')) <> ''
		  AND coalesce(nx.note, '') NOT LIKE 'correlated event:%'
		  AND NOT (t.state = 'blocked' AND nx.note IS NULL AND coalesce(t.correlation_key, '') LIKE 'approval:%')`,
		agentID, since).Scan(&n)
	return n, err
}

// HandOvers is what the chain of a task says about passing work on.
type HandOvers struct {
	// Rounds is how often the agent itself extended the current piece of work,
	// orders not included.
	Rounds int
	// Length is how many tasks agents created for the current piece of work.
	Length int
	// Orders is how often the agent gave one of its subordinates a new piece of
	// work, along the whole chain.
	Orders int
}

// HandOversOf reads the counters of the loop brake off the chain of a task (the
// task itself included), for the agent that wants to extend it.
//
// Rounds and Length answer different questions. A handover back and forth
// between two agents makes the chain longer at every step without anybody
// decomposing anything: counted by length it hits the brake in the middle of
// the second round, counted per station it gets the rounds it needs and still
// stops on an endless ping-pong (#227).
//
// Both look back to the last ORDER and no further (#1058): a task a superior in
// the org chart gave one of its subordinates. A lead that commissions the next
// piece from inside the finished one makes a new piece of work out of it, not a
// longer round. Sending something straight back to the subordinate it came from
// is no order. Orders are what ends a series: they count along the whole chain.
//
// The origin is matched exactly rather than by prefix: "agent:writer-1" is a
// prefix of "agent:writer-10", and a slug that happens to extend another one
// would otherwise inherit its rounds.
func (s *Store) HandOversOf(ctx context.Context, id uuid.UUID, slug string) (HandOvers, error) {
	var h HandOvers
	err := s.pool.QueryRow(ctx, `
		WITH RECURSIVE chain AS (
			SELECT id, parent_task_id, origin, agent_id, 0 AS depth FROM backlog_tasks WHERE id=$1
			UNION ALL
			SELECT t.id, t.parent_task_id, t.origin, t.agent_id, c.depth + 1
			FROM backlog_tasks t JOIN chain c ON t.id = c.parent_task_id
		), marked AS (
			SELECT c.origin, c.depth,
			       c.origin = 'agent:' || boss.slug AND p.origin IS DISTINCT FROM 'agent:' || a.slug AS is_order
			FROM chain c
			JOIN agents a ON a.id = c.agent_id
			LEFT JOIN agents boss ON boss.id = a.supervisor_id AND boss.org_id = a.org_id
			LEFT JOIN backlog_tasks p ON p.id = c.parent_task_id
		), piece AS (
			SELECT COALESCE(MIN(depth) FILTER (WHERE is_order), 2147483647) AS since FROM marked
		)
		SELECT COUNT(*) FILTER (WHERE origin = $2 AND depth < since),
		       COUNT(*) FILTER (WHERE origin LIKE 'agent:%' AND depth <= since),
		       COUNT(*) FILTER (WHERE origin = $2 AND is_order)
		FROM marked, piece`, id, "agent:"+slug).Scan(&h.Rounds, &h.Length, &h.Orders)
	return h, err
}

// ChainStart is the moment the chain a task belongs to began: the created_at of
// its oldest ancestor.
//
// The heartbeat watermark asks with it "what has this run done itself" — and a
// run is the whole chain, not its last segment: a continuation carries on where
// the turn limit cut off, and the comment written before it belongs to the same
// run. Anchoring on the heartbeat's last_fired_at instead would be wrong, since
// the schedule ticks on (and moves that timestamp) while a long run is still
// going.
func (s *Store) ChainStart(ctx context.Context, id uuid.UUID) (time.Time, error) {
	var start time.Time
	err := s.pool.QueryRow(ctx, `
		WITH RECURSIVE chain AS (
			SELECT id, parent_task_id, created_at FROM backlog_tasks WHERE id=$1
			UNION ALL
			SELECT t.id, t.parent_task_id, t.created_at
			FROM backlog_tasks t JOIN chain c ON t.id = c.parent_task_id
		)
		SELECT MIN(created_at) FROM chain`, id).Scan(&start)
	return start, err
}

// CountChildren counts the tasks that emerged directly from a task — the width
// of the decomposition.
func (s *Store) CountChildren(ctx context.Context, parentID uuid.UUID) (int, error) {
	var n int
	err := s.pool.QueryRow(ctx,
		"SELECT COUNT(*) FROM backlog_tasks WHERE parent_task_id=$1", parentID).Scan(&n)
	return n, err
}

// InProgressTitles are the titles of an agent's tasks in progress, the one
// it moved to last first, at most limit — what a call's greeting may
// mention (#513). A chat answer (#483) is left out: its title is only the
// message it answers.
func (s *Store) InProgressTitles(ctx context.Context, agentID uuid.UUID, limit int) ([]string, error) {
	rows, err := s.pool.Query(ctx, `SELECT title FROM backlog_tasks
		WHERE agent_id=$1 AND state='in_progress' AND NOT chat_answer AND archived_at IS NULL
		ORDER BY updated_at DESC LIMIT $2`, agentID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var t string
		if err := rows.Scan(&t); err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// LastDoneSince is the title of the task the agent finished last since t,
// empty when there is none; chat answers are left out as above.
func (s *Store) LastDoneSince(ctx context.Context, agentID uuid.UUID, since time.Time) (string, error) {
	var title string
	err := s.pool.QueryRow(ctx, `SELECT title FROM backlog_tasks
		WHERE agent_id=$1 AND state='done' AND NOT chat_answer AND updated_at >= $2
		ORDER BY updated_at DESC LIMIT 1`, agentID, since).Scan(&title)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", nil
	}
	return title, err
}

func (s *Store) notify(ctx context.Context, agentID uuid.UUID) {
	// The wake signal is best-effort — the periodic tick catches losses.
	_, _ = s.pool.Exec(ctx, "SELECT pg_notify($1,$2)", NotifyChannel, agentID.String())
}

func (s *Store) Get(ctx context.Context, id uuid.UUID) (Task, error) {
	return scanTask(s.pool.QueryRow(ctx, "SELECT "+taskCols+" FROM backlog_tasks WHERE id=$1", id))
}

// ListByAgent returns the active backlog; includeArchived adds the archive.
func (s *Store) ListByAgent(ctx context.Context, agentID uuid.UUID, includeArchived bool) ([]Task, error) {
	filter := " AND archived_at IS NULL"
	if includeArchived {
		filter = ""
	}
	rows, err := s.pool.Query(ctx, "SELECT "+taskCols+` FROM backlog_tasks WHERE agent_id=$1`+filter+`
		ORDER BY (state IN ('done','failed','cancelled')), priority, created_at`, agentID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Task
	for rows.Next() {
		t, err := scanTask(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// ListMax caps a list over several agents.
const ListMax = 200

// ListByAgents returns the tasks of several agents as one list: the open ones,
// what is being worked on first and what waits for somebody after it, or the
// finished ones, newest first. The archive is left out. The caller decides
// which agents; the limit counts after that choice, so a reader who may see
// few agents still gets their tasks.
func (s *Store) ListByAgents(ctx context.Context, agentIDs []uuid.UUID, finished bool, limit int) ([]Task, error) {
	if limit <= 0 || limit > ListMax {
		limit = ListMax
	}
	filter := `state NOT IN ('done','failed','cancelled')
		ORDER BY (state = 'in_progress') DESC, (state = 'blocked') DESC, ` + due + ` DESC, not_before NULLS FIRST, priority, created_at`
	if finished {
		filter = `state IN ('done','failed','cancelled') ORDER BY updated_at DESC`
	}
	rows, err := s.pool.Query(ctx, "SELECT "+taskCols+` FROM backlog_tasks
		WHERE agent_id = ANY($1) AND archived_at IS NULL AND `+filter+` LIMIT $2`, agentIDs, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Task{}
	for rows.Next() {
		t, err := scanTask(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// ListRequestedBy returns the tasks a person gave to these agents, the one
// that moved last first (#1038).
func (s *Store) ListRequestedBy(ctx context.Context, by uuid.UUID, agentIDs []uuid.UUID, limit int) ([]Task, error) {
	rows, err := s.pool.Query(ctx, "SELECT "+taskCols+` FROM backlog_tasks
		WHERE requested_by = $1 AND agent_id = ANY($2) AND archived_at IS NULL
		ORDER BY updated_at DESC LIMIT $3`, by, agentIDs, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Task{}
	for rows.Next() {
		t, err := scanTask(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// SearchMaxResults caps what a search hands out. A search is a look, not an
// export: whoever needs everything takes the archive view.
const SearchMaxResults = 50

// likeEscaper defuses the wildcards of LIKE. Without it a '%' typed into the
// search field would fetch the whole backlog and an '_' would quietly match
// more than it says — the field takes text, not a pattern.
var likeEscaper = strings.NewReplacer(`\`, `\\`, "%", `\%`, "_", `\_`)

// SearchByAgent finds an agent's tasks by their text: title, body, and what a
// run left behind (result, error). It searches the archive along with the
// active board — deliberately, because whoever searches is looking for
// something that is no longer in front of them; a search that stopped at the
// board's edge would find precisely the tasks one could already see.
//
// Newest first: an older task is found by its words, ordered by its date.
func (s *Store) SearchByAgent(ctx context.Context, agentID uuid.UUID, q string, limit int) ([]Task, error) {
	if limit <= 0 || limit > SearchMaxResults {
		limit = SearchMaxResults
	}
	pattern := "%" + likeEscaper.Replace(q) + "%"
	rows, err := s.pool.Query(ctx, "SELECT "+taskCols+` FROM backlog_tasks
		WHERE agent_id=$1 AND (title ILIKE $2 ESCAPE '\' OR body ILIKE $2 ESCAPE '\'
			OR coalesce(result,'') ILIKE $2 ESCAPE '\' OR coalesce(error,'') ILIKE $2 ESCAPE '\')
		ORDER BY created_at DESC
		LIMIT $3`, agentID, pattern, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Task
	for rows.Next() {
		t, err := scanTask(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// ClaimNext fetches the agent's next open task — serially, with SKIP LOCKED so
// that competing dispatchers do not grab the same one.
func (s *Store) ClaimNext(ctx context.Context, agentID uuid.UUID) (Task, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Task{}, err
	}
	defer tx.Rollback(ctx)

	t, err := scanTask(tx.QueryRow(ctx, "SELECT "+taskCols+` FROM backlog_tasks
		WHERE agent_id=$1 AND state='open' AND `+due+`
		ORDER BY priority, created_at
		FOR UPDATE SKIP LOCKED LIMIT 1`, agentID))
	if err != nil {
		return Task{}, err
	}
	if _, err := tx.Exec(ctx,
		"UPDATE backlog_tasks SET state='in_progress', updated_at=now() WHERE id=$1", t.ID); err != nil {
		return Task{}, err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO task_transitions (task_id, from_state, to_state, note)
		VALUES ($1,'open','in_progress','dispatch')`, t.ID); err != nil {
		return Task{}, err
	}
	if err := syncStage(ctx, tx, t.ID, StateInProgress); err != nil {
		return Task{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return Task{}, err
	}
	t.State = StateInProgress
	return t, nil
}

// stateStage maps the lifecycle state onto the default column in which a task
// is then expected. It only applies as long as the task sits in a default
// column (or in none) — a deliberately chosen stage of its own (agent via
// set_stage, human via drag & drop) is never overwritten.
//
// The column names are data: they are seeded per agent (DefaultStages) and
// matched here by name, so renaming them would silently stop auto-follow on
// every board that already exists.
var stateStage = map[string]string{
	StateOpen:       "Backlog",
	StateInProgress: "In Arbeit",
	StateBlocked:    "In Arbeit",
	StateDone:       "Erledigt",
	StateFailed:     "Erledigt",
	StateCancelled:  "Erledigt",
}

// stageContradicts says whether a manual move (human drag, agent set_stage)
// would put a task into a default column that claims a lifecycle it does not
// have: an unfinished task into "Erledigt", or a finished one back into
// "Backlog"/"In Arbeit". A move only changes the column, never the state, so
// either would leave the board saying something the task is not. Columns of
// their own carry no state meaning and stay free.
func stageContradicts(state, stageName string) bool {
	if terminalState(state) {
		return stageName == stateStage[StateOpen] || stageName == stateStage[StateInProgress]
	}
	return stageName == stateStage[StateDone]
}

// checkStageMove refuses a move that stageContradicts — inside the
// transaction of the move, with the task row locked, so a state transition
// cannot slip in between the check and the update.
func checkStageMove(ctx context.Context, tx pgx.Tx, taskID uuid.UUID, stageID *uuid.UUID) error {
	var state string
	if err := tx.QueryRow(ctx,
		"SELECT state FROM backlog_tasks WHERE id=$1 FOR UPDATE", taskID).Scan(&state); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrNotFound
		}
		return err
	}
	if stageID == nil {
		return nil
	}
	var name string
	if err := tx.QueryRow(ctx,
		"SELECT name FROM agent_stages WHERE id=$1", *stageID).Scan(&name); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil // the foreign key answers for an unknown stage
		}
		return err
	}
	if stageContradicts(state, name) {
		return fmt.Errorf("%w: a %s task does not belong in %q", ErrStageContradictsState, state, name)
	}
	return nil
}

// terminalState says whether a state is the end of the task.
func terminalState(state string) bool {
	return state == StateDone || state == StateFailed || state == StateCancelled
}

// syncStage lets the stage follow the new state (within the transaction of the
// state transition). If the target column is missing (renamed/deleted), nothing
// happens — auto-follow is a convenience, never a constraint.
//
// On the transition into a terminal state, auto-follow additionally applies to
// the columns the agent created itself: a completed task does not belong in
// "Recherche", it belongs in "Erledigt". Without this, a terminal task would
// stay behind in every invented column, keeping that column permanently "not
// empty" — and over weeks the board would collect a dozen dead working states.
// Columns created by humans stay untouched here as well: a deliberate placement
// is never overwritten.
func syncStage(ctx context.Context, tx pgx.Tx, taskID uuid.UUID, newState string) error {
	target, ok := stateStage[newState]
	if !ok {
		return nil
	}
	names := make([]string, len(DefaultStages))
	for i, d := range DefaultStages {
		names[i] = d.Name
	}
	_, err := tx.Exec(ctx, `UPDATE backlog_tasks t SET stage_id = s.id
		FROM agent_stages s
		WHERE t.id=$1 AND s.agent_id=t.agent_id AND s.name=$2
		  AND (t.stage_id IS NULL OR t.stage_id IN (
		      SELECT d.id FROM agent_stages d
		      WHERE d.agent_id=t.agent_id
		        AND (d.name = ANY($3) OR ($4 AND d.created_by='agent'))))`,
		taskID, target, names, terminalState(newState))
	return err
}

// transition performs a validated state transition including its history entry.
func (s *Store) transition(ctx context.Context, id uuid.UUID, to, note string, set string, args ...any) (Task, error) {
	return s.transitionFrom(ctx, id, "", to, note, set, args...)
}

// transitionFrom is transition with a guard on the state it starts from.
//
// It exists for the edge where "the state machine allows it" and "it is right
// here" come apart. `open` is reachable from four states — in_progress, blocked,
// failed and cancelled — because four different callers need it. A caller that
// means exactly one of them has to say so, or it silently gets the other three:
// an answer meant for a parked task would restart a running one, and the run
// that was already going would lose its result at `open → done`.
func (s *Store) transitionFrom(ctx context.Context, id uuid.UUID, from, to, note string, set string, args ...any) (Task, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Task{}, err
	}
	defer tx.Rollback(ctx)

	t, err := scanTask(tx.QueryRow(ctx, "SELECT "+taskCols+" FROM backlog_tasks WHERE id=$1 FOR UPDATE", id))
	if err != nil {
		return Task{}, err
	}
	// The guard is inside the transaction, behind the FOR UPDATE: checked
	// outside, the state could change between the look and the write.
	if from != "" && t.State != from {
		return Task{}, fmt.Errorf("%w: %s → %s (expected %s)", ErrInvalidTransition, t.State, to, from)
	}
	if !transitionAllowed(t.State, to) {
		return Task{}, fmt.Errorf("%w: %s → %s", ErrInvalidTransition, t.State, to)
	}
	query := "UPDATE backlog_tasks SET state=$1, updated_at=now()"
	if set != "" {
		query += ", " + set
	}
	query += " WHERE id=$2"
	if _, err := tx.Exec(ctx, query, append([]any{to, id}, args...)...); err != nil {
		return Task{}, err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO task_transitions (task_id, from_state, to_state, note)
		VALUES ($1,$2,$3,$4)`, id, t.State, to, note); err != nil {
		return Task{}, err
	}
	if err := syncStage(ctx, tx, id, to); err != nil {
		return Task{}, err
	}
	// The task has just left an agent column — if that column now stands empty,
	// it goes with it. This keeps the board on the working states that really
	// exist.
	if terminalState(to) {
		if _, err := cleanupEmptyAgentStages(ctx, tx, t.AgentID); err != nil {
			return Task{}, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return Task{}, err
	}
	return s.Get(ctx, id)
}

// BrowserKey is the correlation key of a task that waits for a person at the
// agent's browser (#959).
const BrowserKey = "covey:browser"

// AtBrowser is a task that waits for a person at the agent's browser.
type AtBrowser struct {
	TaskID   uuid.UUID
	Question string
	Since    time.Time
}

// WaitingAtBrowser returns the agent's task that has waited longest for a
// person at its browser, or ErrNotFound.
func (s *Store) WaitingAtBrowser(ctx context.Context, agentID uuid.UUID) (AtBrowser, error) {
	var w AtBrowser
	err := s.pool.QueryRow(ctx, `SELECT t.id, trim(regexp_replace(coalesce(tr.note, ''), '^blocked:', '')), tr.created_at
		FROM backlog_tasks t
		JOIN LATERAL (SELECT note, created_at FROM task_transitions
		               WHERE task_id = t.id AND to_state = 'blocked' ORDER BY id DESC LIMIT 1) tr ON true
		WHERE t.state = 'blocked' AND t.correlation_key = $2 AND t.agent_id = $1 AND t.archived_at IS NULL
		ORDER BY tr.created_at LIMIT 1`, agentID, BrowserKey).Scan(&w.TaskID, &w.Question, &w.Since)
	if errors.Is(err, pgx.ErrNoRows) {
		return w, ErrNotFound
	}
	return w, err
}

// BlockedOn lists the agent's tasks parked under a correlation key, the
// longest waiting first.
func (s *Store) BlockedOn(ctx context.Context, agentID uuid.UUID, key string) ([]uuid.UUID, error) {
	rows, err := s.pool.Query(ctx, `SELECT id FROM backlog_tasks
		WHERE agent_id = $1 AND state = 'blocked' AND correlation_key = $2 AND archived_at IS NULL
		ORDER BY updated_at`, agentID, key)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
}

// Waiting is a parked task and what it waits for.
type Waiting struct {
	ID  uuid.UUID
	Key string
}

// BlockedOnPrefix lists the agent's tasks parked under a key that begins with
// prefix, the longest waiting first.
func (s *Store) BlockedOnPrefix(ctx context.Context, agentID uuid.UUID, prefix string) ([]Waiting, error) {
	rows, err := s.pool.Query(ctx, `SELECT id, correlation_key FROM backlog_tasks
		WHERE agent_id = $1 AND state = 'blocked' AND starts_with(correlation_key, $2) AND archived_at IS NULL
		ORDER BY updated_at`, agentID, prefix)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[Waiting])
}

// Block parks the task: correlation key + runtime session for --resume (spec/12, spec/13).
//
// This clears daemon_retries: the run got far enough to ask a question, so
// whatever connection losses came before it were not a series.
//
// The suggestions are the short answers offered beside the question (#903);
// they belong to this question, so parking again without any clears them.
func (s *Store) Block(ctx context.Context, id uuid.UUID, correlationKey, sessionID, question string, suggestions ...string) (Task, error) {
	if suggestions == nil {
		suggestions = []string{}
	}
	return s.transition(ctx, id, StateBlocked, "blocked: "+question,
		"correlation_key=$3, runtime_session_id=$4, resume_input=NULL, daemon_retries=0, question_suggestions=$5", correlationKey, sessionID, suggestions)
}

// Complete finishes the task (done) or fails it (failed).
func (s *Store) Complete(ctx context.Context, id uuid.UUID, state, result, errMsg string) (Task, error) {
	if state != StateDone && state != StateFailed {
		return Task{}, fmt.Errorf("%w: complete to %s", ErrInvalidTransition, state)
	}
	task, err := s.transition(ctx, id, state, "", "result=$3, error=NULLIF($4,''), correlation_key=NULL", result, errMsg)
	if err == nil && s.OnComplete != nil {
		s.OnComplete(ctx, task)
	}
	return task, err
}

// Reopen resets an in_progress task back to open (e.g. a kill mid-run, or the
// budget stop). The run ended for its own reasons, not because the link died —
// so daemon_retries goes back to zero. Use ReopenAfterDaemonLoss for the other
// case; the two are deliberately separate calls.
func (s *Store) Reopen(ctx context.Context, id uuid.UUID, note string) (Task, error) {
	return s.transition(ctx, id, StateOpen, note, "daemon_retries=0")
}

// ReopenAfterDaemonLoss requeues a task whose sandbox connection dropped
// mid-run and counts that loss. The returned task carries the new count, so the
// caller can decide when a series has gone on long enough to be a standing
// fault rather than a blip — see the orchestrator's maxDaemonLossRetries.
//
// The counting has to happen inside the same transaction as the state change:
// a read-modify-write from outside would lose a loss whenever two runs of the
// same task overlap on a restart, and it is precisely a restart that produces
// these losses.
func (s *Store) ReopenAfterDaemonLoss(ctx context.Context, id uuid.UUID, note string) (Task, error) {
	return s.transition(ctx, id, StateOpen, note, "daemon_retries = daemon_retries + 1")
}

// RequeueOrphaned resets all in_progress tasks back to open at startup. A
// freshly started control-plane process has no live daemon sessions — a task in
// in_progress therefore hung off a sandbox that vanished together with the last
// process (crash/deploy). Without this it would stay stuck forever, because
// tick/ClaimNext only see state='open'. blocked tasks stay untouched (they wake
// up via correlation).
//
// daemon_retries is deliberately left alone here, unlike in Reopen. A restart
// is not proof that the run was fine — a control plane crash-looping on the
// same task is exactly the standing fault the counter exists to catch, and
// clearing it on every start would hide precisely that case.
//
// HA note: correct for a single node (the current state). With several active
// control-plane processes, a restart would reset the running tasks of other
// nodes — that would need cross-node session liveness.
func (s *Store) RequeueOrphaned(ctx context.Context) (int64, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback(ctx)

	rows, err := tx.Query(ctx,
		`UPDATE backlog_tasks SET state='open', updated_at=now()
		 WHERE state='in_progress' RETURNING id`)
	if err != nil {
		return 0, err
	}
	var ids []uuid.UUID
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return 0, err
		}
		ids = append(ids, id)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return 0, err
	}
	for _, id := range ids {
		if _, err := tx.Exec(ctx, `INSERT INTO task_transitions (task_id, from_state, to_state, note)
			VALUES ($1,'in_progress','open','reconcile: control plane restarted')`, id); err != nil {
			return 0, err
		}
		if err := syncStage(ctx, tx, id, StateOpen); err != nil {
			return 0, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return 0, err
	}
	return int64(len(ids)), nil
}

// Retry reschedules a failed or discarded task: back to open, the old
// result/error cleared (the history lives in task_transitions), and the agent
// is woken.
//
// daemon_retries goes with it. Somebody is deliberately asking for another
// attempt — including for a task that was failed BECAUSE of a connection
// series — and that attempt has to start from a clean count, or the task would
// fail again on its first hiccup.
func (s *Store) Retry(ctx context.Context, id uuid.UUID, note string) (Task, error) {
	t, err := s.transition(ctx, id, StateOpen, note,
		"result=NULL, error=NULL, correlation_key=NULL, archived_at=NULL, daemon_retries=0, not_before=NULL")
	if err != nil {
		return t, err
	}
	s.notify(ctx, t.AgentID)
	return t, nil
}

// Archive hides a terminal task from the active backlog. No deletion: history
// and recording references stay complete.
func (s *Store) Archive(ctx context.Context, id uuid.UUID) (Task, error) {
	tag, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET archived_at=now()
		WHERE id=$1 AND archived_at IS NULL AND state IN ('done','failed','cancelled')`, id)
	if err != nil {
		return Task{}, err
	}
	if tag.RowsAffected() == 0 {
		t, err := s.Get(ctx, id)
		if err != nil {
			return t, err
		}
		return t, fmt.Errorf("%w: only completed tasks can be archived (state %s)",
			ErrInvalidTransition, t.State)
	}
	t, err := s.Get(ctx, id)
	if err == nil {
		// Archiving may have emptied an agent column.
		_, _ = cleanupEmptyAgentStages(ctx, s.pool, t.AgentID)
	}
	return t, err
}

// ArchiveTerminalOlderThan archives, org-wide, every terminal task that has not
// been touched for `age`, and afterwards clears out the agent columns that have
// become empty. This is the self-cleanup path: without it every completed card
// keeps its column alive, and a board an agent has worked on for days grows
// into a history instead of a state — the column cleanup alone never fires,
// because the corpse stays lying in the column. Whoever wants to clean up right
// away still has ArchiveTerminal (UI button).
//
// Deliberately time-based instead of "after every run": freshly completed work
// should stay visible on the board, otherwise the work of the last run vanishes
// before the eyes of the person who is about to review it.
func (s *Store) ArchiveTerminalOlderThan(ctx context.Context, age time.Duration) (int64, error) {
	rows, err := s.pool.Query(ctx, `UPDATE backlog_tasks SET archived_at=now()
		WHERE archived_at IS NULL AND state IN ('done','failed','cancelled')
		  AND updated_at < now() - $1::interval
		RETURNING agent_id`, age.String())
	if err != nil {
		return 0, err
	}
	var archived int64
	seen := map[uuid.UUID]bool{}
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return 0, err
		}
		seen[id] = true
		archived++
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return 0, err
	}
	for id := range seen {
		if _, err := cleanupEmptyAgentStages(ctx, s.pool, id); err != nil {
			return archived, err
		}
	}
	return archived, nil
}

// ArchiveTerminal tidies up: archives all terminal tasks of an agent.
func (s *Store) ArchiveTerminal(ctx context.Context, agentID uuid.UUID) (int64, error) {
	tag, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET archived_at=now()
		WHERE agent_id=$1 AND archived_at IS NULL AND state IN ('done','failed','cancelled')`, agentID)
	if err != nil {
		return 0, err
	}
	// Archiving may have emptied agent columns — clear them out.
	_, _ = cleanupEmptyAgentStages(ctx, s.pool, agentID)
	return tag.RowsAffected(), nil
}

// PutOff moves the moment before which an open task is not started; nil is
// now, and wakes the agent.
func (s *Store) PutOff(ctx context.Context, id uuid.UUID, until *time.Time, author, note string) (Task, error) {
	t, err := scanTask(s.pool.QueryRow(ctx, `UPDATE backlog_tasks SET not_before=$2, updated_at=now()
		WHERE id=$1 AND state='open' RETURNING `+taskCols, id, until))
	if errors.Is(err, ErrNotFound) {
		if t, err = s.Get(ctx, id); err != nil {
			return t, err
		}
		return t, fmt.Errorf("%w: only an open task can be put off (state %s)", ErrInvalidTransition, t.State)
	}
	if err != nil {
		return t, err
	}
	if _, err := s.AddNote(ctx, id, author, note); err != nil {
		return t, err
	}
	s.notify(ctx, t.AgentID)
	return t, nil
}

func (s *Store) Cancel(ctx context.Context, id uuid.UUID, note string) (Task, error) {
	return s.transition(ctx, id, StateCancelled, note, "")
}

// CancelByOrigin cancels what one origin handed out and is not finished yet —
// the task with that origin and the continuations it was carried on in. A
// workflow run ended by hand takes back its colleague's step this way (#598).
// It returns how many tasks it cancelled.
func (s *Store) CancelByOrigin(ctx context.Context, orgID uuid.UUID, origin, note string) (int, error) {
	rows, err := s.pool.Query(ctx, `WITH RECURSIVE chain AS (
			SELECT id, state FROM backlog_tasks WHERE org_id = $1 AND origin = $2
			UNION ALL
			SELECT t.id, t.state FROM backlog_tasks t JOIN chain c ON t.parent_task_id = c.id
			WHERE t.origin LIKE 'continuation:%'
		)
		SELECT id FROM chain WHERE state IN ('open', 'in_progress', 'blocked')`, orgID, origin)
	if err != nil {
		return 0, err
	}
	ids, err := pgx.CollectRows(rows, pgx.RowTo[uuid.UUID])
	if err != nil {
		return 0, err
	}
	n := 0
	for _, id := range ids {
		if _, err := s.Cancel(ctx, id, note); err != nil {
			if errors.Is(err, ErrInvalidTransition) {
				continue // finished meanwhile
			}
			return n, err
		}
		n++
	}
	return n, nil
}

// Parked is a task that waits on a person: its question and who gets it.
type Parked struct {
	TaskID   uuid.UUID
	Question string
	Since    time.Time
	// Asked is the human the question goes to — the agent's supervisor, in
	// their direct conversation (chat.DueQuestions). Empty when the agent has
	// no human supervisor: then the question reaches nobody.
	Asked string
}

// ParkedByOrigin reads the parked task one origin handed out, following the
// continuations it was carried on in, as CancelByOrigin does. A workflow run
// learns of its step's task only when it ends (#656); this is how its view
// says that the step waits on a person instead of looking hung.
func (s *Store) ParkedByOrigin(ctx context.Context, orgID uuid.UUID, origin string) (Parked, bool, error) {
	var p Parked
	err := s.pool.QueryRow(ctx, `WITH RECURSIVE chain AS (
			SELECT id, state FROM backlog_tasks WHERE org_id = $1 AND origin = $2
			UNION ALL
			SELECT t.id, t.state FROM backlog_tasks t JOIN chain c ON t.parent_task_id = c.id
			WHERE t.origin LIKE 'continuation:%'
		)
		SELECT t.id,
		       trim(regexp_replace(coalesce(tr.note, ''), '^blocked:', '')),
		       tr.created_at,
		       coalesce(h.display_name, '')
		  FROM chain c
		  JOIN backlog_tasks t ON t.id = c.id
		  JOIN agents a ON a.id = t.agent_id
		  LEFT JOIN humans h ON h.id = a.supervisor_id AND h.org_id = t.org_id
		  JOIN LATERAL (SELECT note, created_at FROM task_transitions
		                 WHERE task_id = t.id AND to_state = 'blocked'
		                 ORDER BY id DESC LIMIT 1) tr ON true
		 WHERE c.state = 'blocked'
		 ORDER BY tr.created_at DESC
		 LIMIT 1`, orgID, origin).Scan(&p.TaskID, &p.Question, &p.Since, &p.Asked)
	if errors.Is(err, pgx.ErrNoRows) {
		return Parked{}, false, nil
	}
	if err != nil {
		return Parked{}, false, err
	}
	return p, true, nil
}

// CorrelateWake is the blocked→working edge (M4): an incoming event with a
// correlation key reopens the parked task with resume input and wakes the
// agent. Returns ErrNotFound if nothing is waiting on the key.
//
// Only within the organisation the event arrived for: a correlation key is a
// natural id of the target system (a ticket number), and two organisations
// with a Zammad each have a ticket 42 each. Matched on the key alone, the
// event of one continued the task of the other, with its customer's text as
// the resume input (#689).
func (s *Store) CorrelateWake(ctx context.Context, orgID uuid.UUID, correlationKey, resumeInput string) (Task, error) {
	t, err := scanTask(s.pool.QueryRow(ctx, "SELECT "+taskCols+` FROM backlog_tasks
		WHERE state='blocked' AND correlation_key=$1 AND org_id=$2
		ORDER BY updated_at LIMIT 1`, correlationKey, orgID))
	if err != nil {
		return Task{}, err
	}
	t, err = s.transition(ctx, t.ID, StateOpen, "correlated event: "+correlationKey,
		"resume_input=$3, priority=1", resumeInput)
	if err != nil {
		return Task{}, err
	}
	s.notify(ctx, t.AgentID)
	return t, nil
}

// Answer is the blocked→open edge for a HUMAN reply. It is CorrelateWake
// addressed by task instead of by correlation key: a person does not know the
// key and does not have to — they answer the task they are looking at.
//
// The text becomes the resume input, the priority goes to the front, the agent
// is woken. Everything that follows is the same path a correlated event takes;
// there is deliberately no second way to resume a parked task.
//
// A task that is not blocked comes back as ErrInvalidTransition. That is the
// answer, not a failure: nobody was waiting, and the caller decides what to
// make of it.
//
// The guard on `blocked` is the load-bearing part, not decoration. Without it
// the same call would also take a task that is RUNNING back to `open` — the
// dispatcher would pick it up a second time, and the run already in flight
// would lose its result when it reports done against a task that no longer
// stands in progress.
func (s *Store) Answer(ctx context.Context, id uuid.UUID, who, resumeInput string) (Task, error) {
	t, err := s.transitionFrom(ctx, id, StateBlocked, StateOpen, "answered by "+who,
		"resume_input=$3, priority=1", resumeInput)
	if err != nil {
		return Task{}, err
	}
	s.notify(ctx, t.AgentID)
	return t, nil
}

// Spoke notes that a person is about to say something in a task. Somebody other
// than the one it is for can steer it from here on, so it no longer reaches
// that person's accounts (#985). The person themselves lifts what a task the
// agent began by itself may not do (#986). Called before the words are written.
func (s *Store) Spoke(ctx context.Context, id uuid.UUID, by *uuid.UUID) error {
	_, err := s.pool.Exec(ctx, `UPDATE backlog_tasks
		SET others_spoke = others_spoke OR requested_by IS DISTINCT FROM $2,
		    self_started = self_started AND requested_by IS DISTINCT FROM $2
		WHERE id=$1 AND requested_by IS NOT NULL
		  AND (self_started OR (requested_by IS DISTINCT FROM $2 AND NOT others_spoke))`, id, by)
	return err
}

// CreateSelfStarted creates a task the agent begins by itself for a person
// (#986), reporting into their conversation.
func (s *Store) CreateSelfStarted(ctx context.Context, orgID, agentID, by, conversationID uuid.UUID, title, body, origin string) (Task, error) {
	row := s.pool.QueryRow(ctx, `INSERT INTO backlog_tasks (id, org_id, agent_id, title, body, origin, priority, stage_id, conversation_id, requested_by, self_started)
		VALUES ($1,$2,$3,$4,$5,$6,5,
			(SELECT id FROM agent_stages WHERE agent_id=$3 ORDER BY position, created_at LIMIT 1), $7, $8, TRUE)
		RETURNING `+taskCols, uuid.New(), orgID, agentID, title, body, origin, conversationID, by)
	t, err := scanTask(row)
	if err != nil {
		return t, err
	}
	s.notify(ctx, agentID)
	return t, nil
}

// InOrg answers whether a task belongs to this organization. The answer is
// deliberately a boolean and not a task: the caller (the taskScoped middleware)
// only wants to check the boundary, not the data.
func (s *Store) InOrg(ctx context.Context, orgID, taskID uuid.UUID) bool {
	var one int
	err := s.pool.QueryRow(ctx,
		"SELECT 1 FROM backlog_tasks WHERE id=$1 AND org_id=$2", taskID, orgID).Scan(&one)
	return err == nil
}

// StageInOrg checks the same for a board column. Columns hang off the agent, so
// the organization is only settled after the join.
func (s *Store) StageInOrg(ctx context.Context, orgID, stageID uuid.UUID) bool {
	var one int
	err := s.pool.QueryRow(ctx, `SELECT 1 FROM agent_stages st JOIN agents a ON a.id = st.agent_id
		WHERE st.id=$1 AND a.org_id=$2`, stageID, orgID).Scan(&one)
	return err == nil
}

func (s *Store) Transitions(ctx context.Context, taskID uuid.UUID) ([]Transition, error) {
	rows, err := s.pool.Query(ctx, `SELECT from_state, to_state, note, created_at
		FROM task_transitions WHERE task_id=$1 ORDER BY id`, taskID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Transition
	for rows.Next() {
		var tr Transition
		if err := rows.Scan(&tr.FromState, &tr.ToState, &tr.Note, &tr.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, tr)
	}
	return out, rows.Err()
}

// HasOpen reports whether the agent has open work (tick decision without an LLM).
func (s *Store) HasOpen(ctx context.Context, agentID uuid.UUID) (bool, error) {
	var n int
	err := s.pool.QueryRow(ctx,
		"SELECT COUNT(*) FROM backlog_tasks WHERE agent_id=$1 AND state='open' AND "+due, agentID).Scan(&n)
	return n > 0, err
}

// --- Stages (Kanban overlay, per agent) ---

const stageCols = "id, agent_id, name, position, color, created_by, created_at"

func scanStage(row pgx.Row) (Stage, error) {
	var st Stage
	err := row.Scan(&st.ID, &st.AgentID, &st.Name, &st.Position, &st.Color, &st.CreatedBy, &st.CreatedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return st, ErrNotFound
	}
	return st, err
}

// ListStages returns an agent's columns in display order.
func (s *Store) ListStages(ctx context.Context, agentID uuid.UUID) ([]Stage, error) {
	rows, err := s.pool.Query(ctx, "SELECT "+stageCols+
		" FROM agent_stages WHERE agent_id=$1 ORDER BY position, created_at", agentID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Stage
	for rows.Next() {
		st, err := scanStage(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, st)
	}
	return out, rows.Err()
}

// querier abstracts pool and transaction so that stage operations can also run
// inside a transaction (SetTaskStageByName).
type querier interface {
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
	Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error)
}

// CreateStage appends a new column at the end (position = max+1) — the human
// path (UI/API); agent columns come into being via EnsureStage.
func (s *Store) CreateStage(ctx context.Context, agentID uuid.UUID, name, color string) (Stage, error) {
	return createStage(ctx, s.pool, agentID, name, color, "human")
}

func createStage(ctx context.Context, q querier, agentID uuid.UUID, name, color, createdBy string) (Stage, error) {
	return scanStage(q.QueryRow(ctx, `INSERT INTO agent_stages (id, agent_id, name, color, position, created_by)
		VALUES ($1,$2,$3,$4,
			(SELECT COALESCE(MAX(position),-1)+1 FROM agent_stages WHERE agent_id=$2),$5)
		RETURNING `+stageCols, uuid.New(), agentID, name, color, createdBy))
}

// DefaultStages are the columns every agent should have from the start — a
// plain Kanban. The first column is the landing zone for new tasks (see
// Create). Colors use the same CSS variables as the frontend. The names are
// German because they are persisted per agent and matched by name (stateStage);
// renaming them needs a migration of the existing boards.
var DefaultStages = []struct{ Name, Color string }{
	{"Backlog", "var(--text-muted)"},
	{"In Arbeit", "var(--text-accent)"},
	{"Erledigt", "var(--text-success)"},
}

// SeedDefaultStages creates the default columns for an agent — idempotent: if
// the agent already has stages, nothing happens. This way every new agent has a
// board from the start, and backfilling existing agents is harmless.
func (s *Store) SeedDefaultStages(ctx context.Context, agentID uuid.UUID) error {
	var n int
	if err := s.pool.QueryRow(ctx,
		"SELECT COUNT(*) FROM agent_stages WHERE agent_id=$1", agentID).Scan(&n); err != nil {
		return err
	}
	if n > 0 {
		return nil
	}
	for _, d := range DefaultStages {
		if _, err := s.CreateStage(ctx, agentID, d.Name, d.Color); err != nil {
			return err
		}
	}
	return nil
}

// UpdateStage changes name, color and position of a column.
func (s *Store) UpdateStage(ctx context.Context, id uuid.UUID, name, color string, position int) (Stage, error) {
	return scanStage(s.pool.QueryRow(ctx, `UPDATE agent_stages SET name=$2, color=$3, position=$4
		WHERE id=$1 RETURNING `+stageCols, id, name, color, position))
}

// DeleteStage removes a column; tasks in it fall back to stage=NULL via the FK.
func (s *Store) DeleteStage(ctx context.Context, id uuid.UUID) error {
	ct, err := s.pool.Exec(ctx, "DELETE FROM agent_stages WHERE id=$1", id)
	if err != nil {
		return err
	}
	if ct.RowsAffected() == 0 {
		return ErrNotFound
	}
	return nil
}

// ReorderStages sets the positions according to the given order.
func (s *Store) ReorderStages(ctx context.Context, agentID uuid.UUID, ordered []uuid.UUID) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	for i, id := range ordered {
		if _, err := tx.Exec(ctx,
			"UPDATE agent_stages SET position=$1 WHERE id=$2 AND agent_id=$3", i, id, agentID); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

// EnsureStage returns the stage of that name or creates it — the way the agent
// "invents" a new column via set_stage. Such columns carry created_by='agent'
// and are cleared out automatically once they run empty.
func (s *Store) EnsureStage(ctx context.Context, agentID uuid.UUID, name string) (Stage, error) {
	return ensureStage(ctx, s.pool, agentID, name)
}

func ensureStage(ctx context.Context, q querier, agentID uuid.UUID, name string) (Stage, error) {
	st, err := scanStage(q.QueryRow(ctx, "SELECT "+stageCols+
		" FROM agent_stages WHERE agent_id=$1 AND name=$2", agentID, name))
	if err == nil {
		return st, nil
	}
	if !errors.Is(err, ErrNotFound) {
		return Stage{}, err
	}
	return createStage(ctx, q, agentID, name, "", "agent")
}

// SetTaskStage moves a task into a stage (nil = no stage). Purely a matter of
// display — no lifecycle transition, no NOTIFY. Clears out empty agent columns
// afterwards (the task might have been the last one in such a column).
//
// A move into a default column that contradicts the task's state is refused
// with ErrStageContradictsState.
func (s *Store) SetTaskStage(ctx context.Context, taskID uuid.UUID, stageID *uuid.UUID) (Task, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Task{}, err
	}
	defer tx.Rollback(ctx)
	if err := checkStageMove(ctx, tx, taskID, stageID); err != nil {
		return Task{}, err
	}
	t, err := scanTask(tx.QueryRow(ctx,
		"UPDATE backlog_tasks SET stage_id=$2, updated_at=now() WHERE id=$1 RETURNING "+taskCols,
		taskID, stageID))
	if err != nil {
		return Task{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return Task{}, err
	}
	_, _ = cleanupEmptyAgentStages(ctx, s.pool, t.AgentID)
	return t, nil
}

// SetTaskStageByName is the agent path (set_stage) in one transaction: ensure
// the stage, move the task, clear out empty agent columns. One transaction, so
// that no concurrent cleanup removes the freshly created column between
// creating it and assigning it.
func (s *Store) SetTaskStageByName(ctx context.Context, agentID, taskID uuid.UUID, name string) (Stage, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Stage{}, err
	}
	defer tx.Rollback(ctx)
	st, err := ensureStage(ctx, tx, agentID, name)
	if err != nil {
		return Stage{}, err
	}
	if err := checkStageMove(ctx, tx, taskID, &st.ID); err != nil {
		return Stage{}, err
	}
	if _, err := tx.Exec(ctx,
		"UPDATE backlog_tasks SET stage_id=$2, updated_at=now() WHERE id=$1", taskID, st.ID); err != nil {
		return Stage{}, err
	}
	if _, err := cleanupEmptyAgentStages(ctx, tx, agentID); err != nil {
		return Stage{}, err
	}
	return st, tx.Commit(ctx)
}

// CleanupEmptyAgentStages clears out columns the agent created itself
// (created_by='agent') and in which no active (unarchived) task is left — the
// agent "invents" those columns while working, so they also disappear again by
// themselves. Columns created by humans stay untouched.
func (s *Store) CleanupEmptyAgentStages(ctx context.Context, agentID uuid.UUID) (int64, error) {
	return cleanupEmptyAgentStages(ctx, s.pool, agentID)
}

func cleanupEmptyAgentStages(ctx context.Context, q querier, agentID uuid.UUID) (int64, error) {
	tag, err := q.Exec(ctx, `DELETE FROM agent_stages s
		WHERE s.agent_id=$1 AND s.created_by='agent'
		  AND NOT EXISTS (SELECT 1 FROM backlog_tasks t
		      WHERE t.stage_id=s.id AND t.archived_at IS NULL)`, agentID)
	if err != nil {
		return 0, err
	}
	return tag.RowsAffected(), nil
}

// --- Notes (proactive interim results on the task) ---

// AddNote appends a note to the task. Empty content is not an error, but it is
// not a note either.
func (s *Store) AddNote(ctx context.Context, taskID uuid.UUID, author, content string) (Note, error) {
	var n Note
	err := s.pool.QueryRow(ctx, `INSERT INTO task_notes (id, task_id, author, content)
		VALUES ($1,$2,$3,$4) RETURNING id, task_id, author, content, created_at`,
		uuid.New(), taskID, author, content).
		Scan(&n.ID, &n.TaskID, &n.Author, &n.Content, &n.CreatedAt)
	return n, err
}

// ListNotes returns a task's notes in chronological order.
func (s *Store) ListNotes(ctx context.Context, taskID uuid.UUID) ([]Note, error) {
	rows, err := s.pool.Query(ctx, `SELECT id, task_id, author, content, created_at
		FROM task_notes WHERE task_id=$1 ORDER BY created_at, id`, taskID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Note
	for rows.Next() {
		var n Note
		if err := rows.Scan(&n.ID, &n.TaskID, &n.Author, &n.Content, &n.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, n)
	}
	return out, rows.Err()
}

// SetReport merges fields an agent reported for its task (covey/report,
// #563). A field reported twice keeps the later value.
func (s *Store) SetReport(ctx context.Context, taskID uuid.UUID, fields map[string]string) error {
	raw, err := json.Marshal(fields)
	if err != nil {
		return err
	}
	tag, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET report = COALESCE(report, '{}'::jsonb) || $2::jsonb WHERE id = $1`, taskID, raw)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return nil
}

// ChainReport walks a task and the tasks it continues, up to the first whose
// origin starts with prefix. It returns that origin and what the chain
// reported, older reports first so a continuation's value wins. ok is false
// when no task in the chain has such an origin.
func (s *Store) ChainReport(ctx context.Context, id uuid.UUID, prefix string) (origin string, report map[string]string, ok bool, err error) {
	rows, err := s.pool.Query(ctx, `
		WITH RECURSIVE chain AS (
			SELECT id, parent_task_id, origin, report, 0 AS depth FROM backlog_tasks WHERE id = $1
			UNION ALL
			SELECT t.id, t.parent_task_id, t.origin, t.report, c.depth + 1
			  FROM backlog_tasks t JOIN chain c ON t.id = c.parent_task_id
			 WHERE c.origin NOT LIKE $2 || '%'
		)
		SELECT origin, report FROM chain ORDER BY depth DESC`, id, prefix)
	if err != nil {
		return "", nil, false, err
	}
	defer rows.Close()
	report = map[string]string{}
	for rows.Next() {
		var o string
		var raw []byte
		if err := rows.Scan(&o, &raw); err != nil {
			return "", nil, false, err
		}
		if strings.HasPrefix(o, prefix) {
			origin, ok = o, true
		}
		if len(raw) > 0 {
			var part map[string]string
			if err := json.Unmarshal(raw, &part); err != nil {
				return "", nil, false, err
			}
			for k, v := range part {
				report[k] = v
			}
		}
	}
	return origin, report, ok, rows.Err()
}

// HasContinuation reports whether a task was continued by a follow-up task
// (the turn limit): its failure is then not the end of the work.
func (s *Store) HasContinuation(ctx context.Context, id uuid.UUID) (bool, error) {
	var yes bool
	err := s.pool.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM backlog_tasks WHERE parent_task_id = $1 AND origin LIKE 'continuation:%')`, id).Scan(&yes)
	return yes, err
}
