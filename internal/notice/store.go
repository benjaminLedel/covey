package notice

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// ErrNone: there is no such thing for this person.
var ErrNone = errors.New("not found")

// Watch is one agent looking for one person.
type Watch struct {
	AgentID uuid.UUID
	HumanID uuid.UUID
	OrgID   uuid.UUID
	Settings
	Since  time.Time
	SaidAt *time.Time
	Error  string
}

// Waiting is a note that has not been said.
type Waiting struct {
	ID uuid.UUID
	Notice
}

// Mute is a matter the person does not want to hear about.
type Mute struct {
	ID        uuid.UUID `json:"id"`
	Matter    string    `json:"-"`
	About     string    `json:"about"`
	CreatedAt time.Time `json:"created_at"`
}

// Past is what came of the last looks.
type Past struct {
	ID        uuid.UUID  `json:"id"`
	About     string     `json:"about"`
	State     string     `json:"state"`
	TaskID    *uuid.UUID `json:"task_id,omitempty"`
	CreatedAt time.Time  `json:"created_at"`
}

type Store struct{ Pool *pgxpool.Pool }

func New(pool *pgxpool.Pool) *Store { return &Store{Pool: pool} }

const watchCols = `w.agent_id, w.human_id, w.org_id, w.enabled, w.look_at, w.begins, w.quiet_from, w.quiet_until, w.per_day, w.zone, w.since, w.said_at, w.error`

func scanWatch(row pgx.CollectableRow) (w Watch, err error) {
	err = row.Scan(&w.AgentID, &w.HumanID, &w.OrgID, &w.On, &w.LookAt, &w.Begins, &w.QuietFrom, &w.QuietUntil, &w.PerDay, &w.Zone, &w.Since, &w.SaidAt, &w.Error)
	return w, err
}

// Get reads what a person chose for an agent; ErrNone before they did.
func (s *Store) Get(ctx context.Context, agent, human uuid.UUID) (Watch, error) {
	rows, _ := s.Pool.Query(ctx, `SELECT `+watchCols+` FROM agent_watches w WHERE agent_id=$1 AND human_id=$2`, agent, human)
	w, err := pgx.CollectExactlyOneRow(rows, scanWatch)
	if errors.Is(err, pgx.ErrNoRows) {
		return w, ErrNone
	}
	return w, err
}

// Put keeps what a person chose. Switched on anew it starts from now.
func (s *Store) Put(ctx context.Context, org, agent, human uuid.UUID, in Settings) error {
	_, err := s.Pool.Exec(ctx, `INSERT INTO agent_watches
			(agent_id, human_id, org_id, enabled, look_at, begins, quiet_from, quiet_until, per_day, zone)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)
		ON CONFLICT (agent_id, human_id) DO UPDATE SET enabled=excluded.enabled, look_at=excluded.look_at, begins=excluded.begins,
			quiet_from=excluded.quiet_from, quiet_until=excluded.quiet_until, per_day=excluded.per_day, zone=excluded.zone,
			next_look=now(), error='',
			since=CASE WHEN agent_watches.enabled THEN agent_watches.since ELSE now() END`,
		agent, human, org, in.On, in.LookAt, in.Begins, in.QuietFrom, in.QuietUntil, in.PerDay, in.Zone)
	return err
}

// ClaimDue takes the looks that are due and sets the next one. An agent that
// is stopped looks at nothing.
func (s *Store) ClaimDue(ctx context.Context, every time.Duration) ([]Watch, error) {
	rows, _ := s.Pool.Query(ctx, `UPDATE agent_watches w SET next_look = now() + $1::interval
		FROM (SELECT x.agent_id, x.human_id FROM agent_watches x
			JOIN agents a ON a.id=x.agent_id AND NOT a.killed AND a.hired_at IS NOT NULL
			WHERE x.enabled AND x.next_look <= now() ORDER BY x.next_look LIMIT 50 FOR UPDATE OF x SKIP LOCKED) d
		WHERE w.agent_id=d.agent_id AND w.human_id=d.human_id RETURNING `+watchCols, every)
	return pgx.CollectRows(rows, scanWatch)
}

// Later puts the next look off and keeps why.
func (s *Store) Later(ctx context.Context, w Watch, at time.Time, failure string) error {
	_, err := s.Pool.Exec(ctx, `UPDATE agent_watches SET next_look=$3, error=$4 WHERE agent_id=$1 AND human_id=$2`, w.AgentID, w.HumanID, at, failure)
	return err
}

// New keeps the items nobody has looked at. The others are still there, so
// they are not forgotten either.
func (s *Store) New(ctx context.Context, w Watch, items []Item) ([]Item, error) {
	if len(items) == 0 {
		return nil, nil
	}
	refs := make([]string, len(items))
	for i, it := range items {
		refs[i] = it.Ref
	}
	rows, _ := s.Pool.Query(ctx, `UPDATE agent_watch_seen SET seen_at=now() WHERE agent_id=$1 AND human_id=$2 AND ref=ANY($3) RETURNING ref`, w.AgentID, w.HumanID, refs)
	seen, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return nil, err
	}
	known := map[string]bool{}
	for _, r := range seen {
		known[r] = true
	}
	var out []Item
	for _, it := range items {
		if !known[it.Ref] {
			known[it.Ref] = true
			out = append(out, it)
		}
	}
	return out, nil
}

// Keep writes down that the items were looked at, together with what came of
// them, so that a failure in between repeats the look and not the message.
func (s *Store) Keep(ctx context.Context, w Watch, items []Item, found []Notice) ([]Waiting, error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	for _, it := range items {
		if _, err := tx.Exec(ctx, `INSERT INTO agent_watch_seen (agent_id, human_id, ref) VALUES ($1,$2,$3) ON CONFLICT DO NOTHING`, w.AgentID, w.HumanID, it.Ref); err != nil {
			return nil, err
		}
	}
	var out []Waiting
	for _, n := range found {
		k := Waiting{ID: uuid.New(), Notice: n}
		if _, err := tx.Exec(ctx, `INSERT INTO agent_notices (id, agent_id, human_id, matter, about, text, step, urgent)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`, k.ID, w.AgentID, w.HumanID, n.Matter, n.About, n.Text, n.Step, n.Urgent); err != nil {
			return nil, err
		}
		out = append(out, k)
	}
	return out, tx.Commit(ctx)
}

// Waiting reads what has not been said, the oldest first, and drops what has
// become old or unwanted.
func (s *Store) Waiting(ctx context.Context, w Watch) ([]Waiting, error) {
	if _, err := s.Pool.Exec(ctx, `UPDATE agent_notices n SET state='dropped', done_at=now()
		WHERE n.agent_id=$1 AND n.human_id=$2 AND n.state='waiting' AND (n.created_at < now() - $3::interval
			OR EXISTS (SELECT 1 FROM agent_notice_mutes m WHERE m.agent_id=n.agent_id AND m.human_id=n.human_id AND m.matter=n.matter))`,
		w.AgentID, w.HumanID, waits); err != nil {
		return nil, err
	}
	rows, _ := s.Pool.Query(ctx, `SELECT id, matter, about, text, step, urgent FROM agent_notices
		WHERE agent_id=$1 AND human_id=$2 AND state='waiting' ORDER BY created_at, id`, w.AgentID, w.HumanID)
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (n Waiting, err error) {
		err = row.Scan(&n.ID, &n.Matter, &n.About, &n.Text, &n.Step, &n.Urgent)
		return n, err
	})
}

// Today counts since the start of the person's day: the messages said and the
// tasks begun.
func (s *Store) Today(ctx context.Context, w Watch, midnight time.Time) (said, begun int, err error) {
	err = s.Pool.QueryRow(ctx, `SELECT count(DISTINCT message_id) FILTER (WHERE state='said'), count(*) FILTER (WHERE state='begun')
		FROM agent_notices WHERE agent_id=$1 AND human_id=$2 AND done_at >= $3`, w.AgentID, w.HumanID, midnight).Scan(&said, &begun)
	return said, begun, err
}

// Say takes notes out of the waiting ones for one message. It answers whether
// all of them were still waiting; only then may the message be written.
func (s *Store) Say(ctx context.Context, w Watch, ids []uuid.UUID, message uuid.UUID) (bool, error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return false, err
	}
	defer tx.Rollback(ctx)
	tag, err := tx.Exec(ctx, `UPDATE agent_notices SET state='said', message_id=$2, done_at=now() WHERE id=ANY($1) AND state='waiting'`, ids, message)
	if err != nil || int(tag.RowsAffected()) != len(ids) {
		return false, err
	}
	if _, err := tx.Exec(ctx, `UPDATE agent_watches SET said_at=now() WHERE agent_id=$1 AND human_id=$2`, w.AgentID, w.HumanID); err != nil {
		return false, err
	}
	return true, tx.Commit(ctx)
}

// Begin takes one note out for a task.
func (s *Store) Begin(ctx context.Context, id uuid.UUID) (bool, error) {
	tag, err := s.Pool.Exec(ctx, `UPDATE agent_notices SET state='begun', done_at=now() WHERE id=$1 AND state='waiting'`, id)
	return err == nil && tag.RowsAffected() == 1, err
}

// Begun notes which task it became.
func (s *Store) Begun(ctx context.Context, id, task uuid.UUID) error {
	_, err := s.Pool.Exec(ctx, `UPDATE agent_notices SET task_id=$2 WHERE id=$1`, id, task)
	return err
}

// Unbegin puts it back when the task could not be made.
func (s *Store) Unbegin(ctx context.Context, id uuid.UUID) error {
	_, err := s.Pool.Exec(ctx, `UPDATE agent_notices SET state='waiting', done_at=NULL WHERE id=$1 AND state='begun' AND task_id IS NULL`, id)
	return err
}

// Resting are the matters a person has just heard about, or is about to.
func (s *Store) Resting(ctx context.Context, w Watch, rest time.Duration) ([]string, error) {
	rows, _ := s.Pool.Query(ctx, `SELECT DISTINCT matter FROM agent_notices WHERE agent_id=$1 AND human_id=$2
		AND (state='waiting' OR (state IN ('said','begun') AND done_at > now() - $3::interval))`, w.AgentID, w.HumanID, rest)
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// Open is a task of the person that got stuck.
type Open struct {
	TaskID uuid.UUID
	Title  string
	State  string
	Text   string
	Since  time.Time
}

// Unfinished are the tasks that have waited for the person's answer for a day,
// and those that failed without a conversation to say it in.
func (s *Store) Unfinished(ctx context.Context, w Watch) ([]Open, error) {
	rows, _ := s.Pool.Query(ctx, `SELECT t.id, t.title, t.state, left(coalesce(q.text, t.error, ''), 800), x.at
		FROM backlog_tasks t
		JOIN LATERAL (SELECT max(created_at) AS at FROM task_transitions WHERE task_id=t.id AND to_state=t.state) x ON TRUE
		LEFT JOIN LATERAL (SELECT text FROM conversation_messages WHERE task_id=t.id AND kind='question' ORDER BY created_at DESC LIMIT 1) q ON TRUE
		WHERE t.agent_id=$1 AND t.requested_by=$2
		  AND ((t.state='blocked' AND q.text IS NOT NULL) OR (t.state='failed' AND t.conversation_id IS NULL))
		  AND x.at < now() - $3::interval AND x.at > now() - interval '14 days'
		ORDER BY x.at DESC LIMIT 10`, w.AgentID, w.HumanID, Unanswered)
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (u Open, err error) {
		err = row.Scan(&u.TaskID, &u.Title, &u.State, &u.Text, &u.Since)
		return u, err
	})
}

// Lately names the matters of the last week.
func (s *Store) Lately(ctx context.Context, w Watch) ([]string, error) {
	rows, _ := s.Pool.Query(ctx, `SELECT about FROM agent_notices WHERE agent_id=$1 AND human_id=$2 AND state<>'dropped'
		AND created_at > now() - interval '7 days' ORDER BY created_at DESC LIMIT 30`, w.AgentID, w.HumanID)
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// History is the same for the person to look at.
func (s *Store) History(ctx context.Context, agent, human uuid.UUID) ([]Past, error) {
	rows, _ := s.Pool.Query(ctx, `SELECT id, about, state, task_id, created_at FROM agent_notices
		WHERE agent_id=$1 AND human_id=$2 AND state IN ('said','begun') ORDER BY created_at DESC LIMIT 10`, agent, human)
	out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (p Past, err error) {
		err = row.Scan(&p.ID, &p.About, &p.State, &p.TaskID, &p.CreatedAt)
		return p, err
	})
	if out == nil {
		out = []Past{}
	}
	return out, err
}

// Mutes are the matters a person does not want to hear about.
func (s *Store) Mutes(ctx context.Context, agent, human uuid.UUID) ([]Mute, error) {
	rows, _ := s.Pool.Query(ctx, `SELECT id, matter, about, created_at FROM agent_notice_mutes
		WHERE agent_id=$1 AND human_id=$2 ORDER BY created_at DESC, id`, agent, human)
	out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (m Mute, err error) {
		err = row.Scan(&m.ID, &m.Matter, &m.About, &m.CreatedAt)
		return m, err
	})
	if out == nil {
		out = []Mute{}
	}
	return out, err
}

// Mute keeps the matter of a note from being said again.
func (s *Store) Mute(ctx context.Context, agent, human, notice uuid.UUID) error {
	tag, err := s.Pool.Exec(ctx, `INSERT INTO agent_notice_mutes (id, agent_id, human_id, matter, about)
		SELECT gen_random_uuid(), agent_id, human_id, matter, about FROM agent_notices WHERE id=$3 AND agent_id=$1 AND human_id=$2
		ON CONFLICT (agent_id, human_id, matter) DO UPDATE SET about=excluded.about`, agent, human, notice)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNone
	}
	return err
}

// Unmute takes that back.
func (s *Store) Unmute(ctx context.Context, agent, human, id uuid.UUID) error {
	tag, err := s.Pool.Exec(ctx, `DELETE FROM agent_notice_mutes WHERE id=$3 AND agent_id=$1 AND human_id=$2`, agent, human, id)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNone
	}
	return err
}

// Forget removes what is of no use any more.
func (s *Store) Forget(ctx context.Context) error {
	if _, err := s.Pool.Exec(ctx, `DELETE FROM agent_watch_seen WHERE seen_at < now() - interval '60 days'`); err != nil {
		return err
	}
	_, err := s.Pool.Exec(ctx, `DELETE FROM agent_notices WHERE created_at < now() - interval '90 days'`)
	return err
}
