package backlog

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Routine is something an agent repeats on its own account (#957): at every
// time of its rhythm it becomes a task that reports into its conversation.
type Routine struct {
	ID             uuid.UUID  `json:"id"`
	OrgID          uuid.UUID  `json:"-"`
	AgentID        uuid.UUID  `json:"agent_id"`
	ConversationID *uuid.UUID `json:"conversation_id,omitempty"`
	Title          string     `json:"title"`
	Body           string     `json:"body"`
	// Rhythm is the written form; ParseRhythm reads it.
	Rhythm      string     `json:"rhythm"`
	Zone        string     `json:"zone,omitempty"`
	CreatedBy   string     `json:"created_by"`
	// RequestedBy is the person its runs are for (#962).
	RequestedBy *uuid.UUID `json:"requested_by,omitempty"`
	CreatedAt   time.Time  `json:"created_at"`
	NextAt      time.Time  `json:"next_at"`
	LastFiredAt *time.Time `json:"last_fired_at,omitempty"`
	// Pending: the task of the last run is still open, so none starts beside it.
	Pending bool `json:"pending"`
}

const (
	// MaxRoutines is how many an agent keeps; every one of them costs a run
	// each time.
	MaxRoutines = 20
	// OriginRoutine marks the task of one run: "routine:<slug>".
	OriginRoutine = "routine"
	// NothingNew is the result of a run that has nothing to tell. It is kept
	// at the task and not said in the conversation.
	NothingNew = "nothing new"
)

// ErrRoutinePending: the task of the last run is still open.
var ErrRoutinePending = errors.New("the last run is still open")

// The continuation of a run that hit its turn limit carries the same work on.
const routineCols = `r.id, r.org_id, r.agent_id, r.conversation_id, r.title, r.body, r.rhythm, r.zone,
	r.created_by, r.requested_by, r.created_at, r.next_at, r.last_fired_at,
	EXISTS (SELECT 1 FROM backlog_tasks t
		WHERE t.agent_id=r.agent_id AND t.title=r.title
		  AND t.conversation_id IS NOT DISTINCT FROM r.conversation_id
		  AND (t.origin LIKE 'routine:%' OR t.origin LIKE 'continuation:%')
		  AND t.state NOT IN ('done','failed','cancelled'))`

func scanRoutine(row pgx.Row) (Routine, error) {
	var r Routine
	err := row.Scan(&r.ID, &r.OrgID, &r.AgentID, &r.ConversationID, &r.Title, &r.Body, &r.Rhythm, &r.Zone,
		&r.CreatedBy, &r.RequestedBy, &r.CreatedAt, &r.NextAt, &r.LastFiredAt, &r.Pending)
	if errors.Is(err, pgx.ErrNoRows) {
		return r, ErrNotFound
	}
	return r, err
}

// SetRoutine sets something recurring up, or changes the one of the same
// title in the same conversation.
func (s *Store) SetRoutine(ctx context.Context, r Routine, now time.Time) (Routine, error) {
	r.Title = strings.TrimSpace(r.Title)
	if r.Title == "" {
		return r, errors.New("title is missing")
	}
	rhythm, err := ParseRhythm(r.Rhythm)
	if err != nil {
		return r, err
	}
	next := rhythm.First(ClockIn(now, r.Zone))
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return r, err
	}
	defer tx.Rollback(ctx)
	var others int
	if err := tx.QueryRow(ctx, `SELECT count(*) FROM agent_routines WHERE agent_id=$1
		AND NOT (lower(title)=lower($2) AND conversation_id IS NOT DISTINCT FROM $3)`,
		r.AgentID, r.Title, r.ConversationID).Scan(&others); err != nil {
		return r, err
	}
	if others >= MaxRoutines {
		return r, fmt.Errorf("%d recurring tasks already — end one that is no longer needed first", others)
	}
	var id uuid.UUID
	if err := tx.QueryRow(ctx, `INSERT INTO agent_routines
			(id, org_id, agent_id, conversation_id, title, body, rhythm, zone, created_by, next_at, requested_by)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)
		ON CONFLICT (agent_id, COALESCE(conversation_id, '00000000-0000-0000-0000-000000000000'::uuid), lower(title))
		DO UPDATE SET title=EXCLUDED.title, body=EXCLUDED.body, rhythm=EXCLUDED.rhythm, zone=EXCLUDED.zone, next_at=EXCLUDED.next_at, requested_by=EXCLUDED.requested_by
		RETURNING id`,
		uuid.New(), r.OrgID, r.AgentID, r.ConversationID, r.Title, r.Body, rhythm.String(), r.Zone, r.CreatedBy, next, r.RequestedBy).Scan(&id); err != nil {
		return r, err
	}
	out, err := scanRoutine(tx.QueryRow(ctx, `SELECT `+routineCols+` FROM agent_routines r WHERE r.id=$1`, id))
	if err != nil {
		return r, err
	}
	return out, tx.Commit(ctx)
}

// Routines lists what an agent repeats, the next one first.
func (s *Store) Routines(ctx context.Context, agentID uuid.UUID) ([]Routine, error) {
	return s.routines(ctx, `r.agent_id=$1`, agentID)
}

// RoutinesOf lists what it repeats for one conversation, or for none: what a
// run or a chat may know of, since the others belong to other people.
func (s *Store) RoutinesOf(ctx context.Context, agentID uuid.UUID, conversationID *uuid.UUID) ([]Routine, error) {
	return s.routines(ctx, `r.agent_id=$1 AND r.conversation_id IS NOT DISTINCT FROM $2`, agentID, conversationID)
}

func (s *Store) routines(ctx context.Context, where string, args ...any) ([]Routine, error) {
	rows, err := s.pool.Query(ctx, `SELECT `+routineCols+` FROM agent_routines r WHERE `+where+` ORDER BY r.next_at, r.title`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Routine{}
	for rows.Next() {
		r, err := scanRoutine(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// Routine reads one of an agent's.
func (s *Store) Routine(ctx context.Context, agentID, id uuid.UUID) (Routine, error) {
	return scanRoutine(s.pool.QueryRow(ctx, `SELECT `+routineCols+` FROM agent_routines r WHERE r.agent_id=$1 AND r.id=$2`, agentID, id))
}

// EndRoutine ends one; a task it already created stays.
func (s *Store) EndRoutine(ctx context.Context, agentID, id uuid.UUID) error {
	tag, err := s.pool.Exec(ctx, `DELETE FROM agent_routines WHERE agent_id=$1 AND id=$2`, agentID, id)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// ClaimDueRoutines takes the routines whose time has come and moves each to
// its next time. A stopped or unhired agent's are left alone: they are due
// once it works again, and then once, however many times were missed.
func (s *Store) ClaimDueRoutines(ctx context.Context) ([]Routine, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	rows, err := tx.Query(ctx, `SELECT `+routineCols+` FROM agent_routines r
		JOIN agents a ON a.id=r.agent_id
		JOIN organizations org ON org.id=a.org_id
		WHERE r.next_at <= now() AND NOT a.killed AND NOT org.fleet_killed AND a.hired_at IS NOT NULL
		ORDER BY r.next_at FOR UPDATE OF r SKIP LOCKED`)
	if err != nil {
		return nil, err
	}
	var due []Routine
	for rows.Next() {
		r, err := scanRoutine(rows)
		if err != nil {
			rows.Close()
			return nil, err
		}
		due = append(due, r)
	}
	rows.Close()
	if err := rows.Err(); err != nil || len(due) == 0 {
		return nil, err
	}
	now := time.Now()
	for i := range due {
		rhythm, err := ParseRhythm(due[i].Rhythm)
		if err != nil {
			return nil, fmt.Errorf("routine %s: %w", due[i].ID, err)
		}
		due[i].NextAt = rhythm.Next(ClockIn(now, due[i].Zone))
		if _, err := tx.Exec(ctx, `UPDATE agent_routines SET next_at=$2, last_fired_at=now() WHERE id=$1`, due[i].ID, due[i].NextAt); err != nil {
			return nil, err
		}
	}
	return due, tx.Commit(ctx)
}

// RunRoutine creates the task of one run, unless the last one is still open.
func (s *Store) RunRoutine(ctx context.Context, r Routine, slug string) (Task, error) {
	if r.Pending {
		return Task{}, ErrRoutinePending
	}
	body := r.Body
	if body == "" {
		body = r.Title
	}
	body += "\n\n(You do this again and again: " + r.Rhythm + ". This is one run of it; the next comes by itself, so create no task for it. "
	if r.ConversationID != nil {
		body += `Your result is said in the conversation it was asked for in. If nobody there needs to hear anything this time, make the result exactly "` + NothingNew + `" and nothing is said. `
	}
	body += "Once it has served its purpose, end it with covey/stop_repeating.)"
	return s.create(ctx, r.OrgID, r.AgentID, r.Title, body, OriginRoutine+":"+slug, 0, r.ConversationID, false, false, nil, r.RequestedBy)
}

// TouchRoutine notes a run started by hand; the rhythm goes on as it was.
func (s *Store) TouchRoutine(ctx context.Context, id uuid.UUID) error {
	_, err := s.pool.Exec(ctx, `UPDATE agent_routines SET last_fired_at=now() WHERE id=$1`, id)
	return err
}

// ZoneOf is the zone of whoever wrote last in a conversation, as their client
// named it; empty where nobody's is known.
func (s *Store) ZoneOf(ctx context.Context, conversationID *uuid.UUID) string {
	if conversationID == nil {
		return ""
	}
	var zone string
	_ = s.pool.QueryRow(ctx, `SELECT meta->>'zone' FROM conversation_messages
		WHERE conversation_id=$1 AND meta ? 'zone' ORDER BY created_at DESC LIMIT 1`, conversationID).Scan(&zone)
	return zone
}
