package messenger

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

// CodeTTL is how long a code from the profile can be used.
const CodeTTL = 10 * time.Minute

// Link is a person's account at a messenger.
type Link struct {
	Channel    string     `json:"channel"`
	Account    uuid.UUID  `json:"-"`
	Chat       string     `json:"-"`
	Name       string     `json:"name"`
	Lang       string     `json:"-"`
	Zone       string     `json:"-"`
	Agent      *uuid.UUID `json:"agent_id,omitempty"`
	Everything bool       `json:"everything"`
	LinkedAt   time.Time  `json:"linked_at"`
}

// Store keeps who is linked and what was delivered.
type Store struct{ Pool *pgxpool.Pool }

const linkCols = `channel, account_id, chat_id, name, lang, zone, agent_id, everything, linked_at`

func scanLink(row pgx.Row) (*Link, error) {
	var l Link
	err := row.Scan(&l.Channel, &l.Account, &l.Chat, &l.Name, &l.Lang, &l.Zone, &l.Agent, &l.Everything, &l.LinkedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	return &l, err
}

// Of is the login's link at a channel, nil without one.
func (s Store) Of(ctx context.Context, account uuid.UUID, channel string) (*Link, error) {
	return scanLink(s.Pool.QueryRow(ctx, `SELECT `+linkCols+` FROM messenger_links WHERE account_id=$1 AND channel=$2`, account, channel))
}

func (s Store) byChat(ctx context.Context, channel, chat string) (*Link, error) {
	return scanLink(s.Pool.QueryRow(ctx, `SELECT `+linkCols+` FROM messenger_links WHERE channel=$1 AND chat_id=$2`, channel, chat))
}

func hash(code string) []byte {
	h := sha256.Sum256([]byte(code))
	return h[:]
}

// NewCode answers a code that links the login once. One it had before ends.
func (s Store) NewCode(ctx context.Context, account uuid.UUID, channel string, agent *uuid.UUID, lang, zone string) (string, error) {
	raw := make([]byte, 24)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	code := base64.RawURLEncoding.EncodeToString(raw)
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `DELETE FROM messenger_codes WHERE (account_id=$1 AND channel=$2) OR created_at < now() - $3::interval`,
		account, channel, CodeTTL); err != nil {
		return "", err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO messenger_codes (code_hash, channel, account_id, agent_id, lang, zone) VALUES ($1,$2,$3,$4,$5,$6)`,
		hash(code), channel, account, agent, lang, zone); err != nil {
		return "", err
	}
	return code, tx.Commit(ctx)
}

// redeem links the chat to the login the code was made for. A chat belongs to
// one login and a login has one chat: what stood there before gives way.
func (s Store) redeem(ctx context.Context, channel, code, chat, name string) (*Link, error) {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)
	l := Link{Channel: channel, Chat: chat, Name: name}
	err = tx.QueryRow(ctx, `DELETE FROM messenger_codes WHERE code_hash=$1 AND channel=$2 AND created_at > now() - $3::interval
		RETURNING account_id, agent_id, lang, zone`, hash(code), channel, CodeTTL).Scan(&l.Account, &l.Agent, &l.Lang, &l.Zone)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if _, err := tx.Exec(ctx, `DELETE FROM messenger_links WHERE channel=$1 AND (chat_id=$2 OR account_id=$3)`, channel, chat, l.Account); err != nil {
		return nil, err
	}
	err = tx.QueryRow(ctx, `INSERT INTO messenger_links (channel, account_id, chat_id, name, lang, zone, agent_id)
		VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING everything, linked_at`,
		channel, l.Account, chat, name, l.Lang, l.Zone, l.Agent).Scan(&l.Everything, &l.LinkedAt)
	if err != nil {
		return nil, err
	}
	return &l, tx.Commit(ctx)
}

// Unlink ends the login's link.
func (s Store) Unlink(ctx context.Context, account uuid.UUID, channel string) error {
	_, err := s.Pool.Exec(ctx, `WITH gone AS (DELETE FROM messenger_links WHERE account_id=$1 AND channel=$2 RETURNING chat_id)
		DELETE FROM messenger_sent WHERE channel=$2 AND chat_id IN (SELECT chat_id FROM gone)`, account, channel)
	return err
}

// SetEverything decides whether what nobody asked for in the messenger comes too.
func (s Store) SetEverything(ctx context.Context, account uuid.UUID, channel string, on bool) error {
	_, err := s.Pool.Exec(ctx, `UPDATE messenger_links SET everything=$3 WHERE account_id=$1 AND channel=$2`, account, channel, on)
	return err
}

func (s Store) setAgent(ctx context.Context, l *Link, agent uuid.UUID) error {
	l.Agent = &agent
	_, err := s.Pool.Exec(ctx, `UPDATE messenger_links SET agent_id=$3 WHERE channel=$1 AND chat_id=$2`, l.Channel, l.Chat, agent)
	return err
}

// sentRow is a delivered thing as a reply or a button finds it.
type sentRow struct {
	Kind    string
	Subject uuid.UUID
	Open    bool
	// Of a message: its agent, what it is, its suggestions as stored.
	Agent       uuid.UUID
	MessageKind string
	Suggestions string
}

func (s Store) sent(ctx context.Context, l *Link, external string) (*sentRow, error) {
	var r sentRow
	var agent *uuid.UUID
	err := s.Pool.QueryRow(ctx, `SELECT s.kind, s.subject_id, s.open AND s.state='sent', m.author_id, coalesce(m.kind,''), coalesce(m.meta->>'suggestions','')
		FROM messenger_sent s LEFT JOIN conversation_messages m ON s.kind='message' AND m.id=s.subject_id
		WHERE s.channel=$1 AND s.chat_id=$2 AND s.external_id=$3`, l.Channel, l.Chat, external).
		Scan(&r.Kind, &r.Subject, &r.Open, &agent, &r.MessageKind, &r.Suggestions)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if agent != nil {
		r.Agent = *agent
	}
	return &r, err
}

// here says where a link may deliver from: a seat that still holds, in an
// organisation that allows the channel, in a direct conversation. Then one of
// two: the person last wrote there from this channel, or they want everything
// and have not read it elsewhere for a minute.
const (
	hereJoin = ` FROM messenger_links l
	JOIN humans h ON h.account_id=l.account_id AND (h.expires_at IS NULL OR h.expires_at > now())
	JOIN organizations o ON o.id=h.org_id AND (o.personal_account_id IS NOT NULL OR l.channel = ANY(o.messengers))
	JOIN conversation_members cm ON cm.member_kind='human' AND cm.member_id=h.id AND cm.left_at IS NULL
	JOIN conversations c ON c.id=cm.conversation_id AND c.kind='direct' `
	lastVia = `(SELECT p.meta->>'via' FROM conversation_messages p WHERE p.conversation_id=c.id AND p.author_kind='human'
	            ORDER BY p.created_at DESC LIMIT 1)`
)

func wanted(at string) string {
	return `(coalesce(` + lastVia + `,'') = l.channel OR (l.everything AND NOT cm.muted AND ` + at + ` < now() - interval '1 minute'
	         AND (cm.last_read_at IS NULL OR cm.last_read_at < ` + at + `)))`
}

func unsent(kind, subject string) string {
	return ` NOT EXISTS (SELECT 1 FROM messenger_sent s WHERE s.channel=l.channel AND s.chat_id=l.chat_id
	          AND s.kind='` + kind + `' AND s.subject_id=` + subject + ` AND NOT (s.state='retry' AND s.at <= now())) `
}

// waiting is what is still open about a question or a suggestion.
const waiting = `CASE WHEN m.kind='question' THEN coalesce(t.state,'')='blocked' AND NOT EXISTS (SELECT 1 FROM conversation_messages n
	                    WHERE n.task_id=m.task_id AND n.kind='question' AND n.created_at > m.created_at)
	               ELSE NOT EXISTS (SELECT 1 FROM conversation_messages n WHERE n.conversation_id=m.conversation_id
	                    AND n.author_kind='human' AND n.created_at > m.created_at) END`

// item is one thing to deliver or to settle.
type item struct {
	Link
	Kind     string
	Subject  uuid.UUID
	External string
	Seat     Seat
	AgentID  uuid.UUID
	Agent    string
	// Of a message.
	MessageKind, Text string
	Meta              map[string]string
	Report            bool
	Files             []uuid.UUID
	Waits             bool
	// Of an approval.
	Action, Status string
	Params         []byte
	MayApprove     bool
}

const itemLink = `l.channel, l.account_id, l.chat_id, l.name, l.lang, l.zone, l.agent_id, l.everything, l.linked_at`

func (i *item) link() []any {
	return []any{&i.Channel, &i.Account, &i.Chat, &i.Name, &i.Lang, &i.Zone, &i.Link.Agent, &i.Everything, &i.LinkedAt}
}

const messageCols = `, m.id, h.id, h.org_id, h.email, h.role, a.id, a.display_name, m.kind, m.text, coalesce(m.meta,'{}'::jsonb),
	coalesce(CASE m.kind WHEN 'result' THEN t.result WHEN 'error' THEN t.error END, m.text) <> m.text,
	ARRAY(SELECT x.id FROM conversation_attachments x WHERE x.message_id=m.id ORDER BY x.id), `

const messageJoin = ` JOIN conversation_messages m ON m.conversation_id=c.id AND m.author_kind='agent'
	JOIN agents a ON a.id=m.author_id
	LEFT JOIN backlog_tasks t ON t.id=m.task_id `

func (i *item) message() []any {
	i.Kind = "message"
	return append(i.link(), &i.Subject, &i.Seat.ID, &i.Seat.OrgID, &i.Seat.Email, &i.Seat.Role, &i.AgentID, &i.Agent, &i.MessageKind, &i.Text,
		&i.Meta, &i.Report, &i.Files, &i.Waits)
}

const approvalCols = `, ap.id, h.id, h.org_id, h.email, h.role, a.id, a.display_name, ap.action, ap.status, ap.params,
	o.personal_account_id IS NOT NULL OR o.messenger_approvals`

const approvalJoin = ` JOIN backlog_tasks t ON t.conversation_id=c.id
	JOIN approvals ap ON ap.task_id=t.id JOIN agents a ON a.id=ap.agent_id `

func (i *item) approval() []any {
	i.Kind = "approval"
	return append(i.link(), &i.Subject, &i.Seat.ID, &i.Seat.OrgID, &i.Seat.Email, &i.Seat.Role, &i.AgentID, &i.Agent, &i.Action, &i.Status,
		&i.Params, &i.MayApprove)
}

func (s Store) items(ctx context.Context, dest func(*item) []any, sql string, args ...any) ([]item, error) {
	rows, err := s.Pool.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []item
	for rows.Next() {
		var i item
		if err := rows.Scan(dest(&i)...); err != nil {
			return nil, err
		}
		out = append(out, i)
	}
	return out, rows.Err()
}

// due is what is to be delivered now, the oldest first, messages before
// approvals.
func (s Store) due(ctx context.Context, channel string) ([]item, error) {
	out, err := s.items(ctx, (*item).message, `SELECT `+itemLink+messageCols+waiting+hereJoin+messageJoin+`
		WHERE l.channel=$1 AND m.created_at > greatest(l.linked_at, now() - interval '1 day') AND `+wanted("m.created_at")+`
		  AND `+unsent("message", "m.id")+` AND NOT (m.kind='question' AND coalesce(t.state,'')<>'blocked')
		ORDER BY m.created_at, m.id LIMIT 50`, channel)
	if err != nil {
		return nil, err
	}
	more, err := s.items(ctx, (*item).approval, `SELECT `+itemLink+approvalCols+hereJoin+approvalJoin+`
		WHERE l.channel=$1 AND ap.status='pending' AND ap.requested_at > greatest(l.linked_at, now() - interval '1 day')
		  AND `+wanted("ap.requested_at")+` AND `+unsent("approval", "ap.id")+`
		ORDER BY ap.requested_at LIMIT 20`, channel)
	return append(out, more...), err
}

// settled is what was delivered open and no longer is.
func (s Store) settled(ctx context.Context, channel string) ([]item, error) {
	const sent = ` JOIN messenger_sent s ON s.channel=l.channel AND s.chat_id=l.chat_id AND s.open AND s.state IN ('sent','pressed') `
	out, err := s.items(ctx, func(i *item) []any { return append(i.message(), &i.External) },
		`SELECT `+itemLink+messageCols+waiting+`, s.external_id`+hereJoin+messageJoin+sent+` AND s.kind='message' AND s.subject_id=m.id
		 WHERE l.channel=$1 AND NOT (`+waiting+`) LIMIT 50`, channel)
	if err != nil {
		return nil, err
	}
	more, err := s.items(ctx, func(i *item) []any { return append(i.approval(), &i.External) },
		`SELECT `+itemLink+approvalCols+`, s.external_id`+hereJoin+approvalJoin+sent+` AND s.kind='approval' AND s.subject_id=ap.id
		 WHERE l.channel=$1 AND ap.status<>'pending' LIMIT 50`, channel)
	return append(out, more...), err
}

// claim takes a delivery; 0: somebody else has it.
func (s Store) claim(ctx context.Context, i item) (tries int, err error) {
	err = s.Pool.QueryRow(ctx, `INSERT INTO messenger_sent AS s (channel, chat_id, kind, subject_id, state) VALUES ($1,$2,$3,$4,'sending')
		ON CONFLICT (channel, chat_id, kind, subject_id) DO UPDATE SET state='sending', tries=s.tries+1
		WHERE s.state='retry' AND s.at <= now() RETURNING tries`, i.Channel, i.Chat, i.Kind, i.Subject).Scan(&tries)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, nil
	}
	return tries, err
}

func (s Store) mark(ctx context.Context, i item, state, external string, open bool, in time.Duration) error {
	_, err := s.Pool.Exec(ctx, `UPDATE messenger_sent SET state=$5, external_id=$6, open=$7, at=now()+$8::interval
		WHERE channel=$1 AND chat_id=$2 AND kind=$3 AND subject_id=$4`, i.Channel, i.Chat, i.Kind, i.Subject, state, external, open, in)
	return err
}

// purge forgets deliveries nobody replies to any more, and closes what has
// stood open for a week.
func (s Store) purge(ctx context.Context) error {
	_, err := s.Pool.Exec(ctx, `DELETE FROM messenger_sent WHERE at < now() - interval '30 days'`)
	if err == nil {
		_, err = s.Pool.Exec(ctx, `UPDATE messenger_sent SET open=false WHERE open AND at < now() - interval '7 days'`)
	}
	return err
}

// busy are the chats whose last message is being worked on.
func (s Store) busy(ctx context.Context, channel string) ([]string, error) {
	rows, err := s.Pool.Query(ctx, `SELECT DISTINCT l.chat_id`+hereJoin+`
		JOIN LATERAL (SELECT p.meta->>'via' AS via, p.triage_state, p.created_at FROM conversation_messages p
		              WHERE p.conversation_id=c.id AND p.author_kind='human' ORDER BY p.created_at DESC LIMIT 1) p ON true
		WHERE l.channel=$1 AND p.via=l.channel AND p.created_at > now() - interval '10 minutes'
		  AND (p.triage_state='pending' OR EXISTS (SELECT 1 FROM backlog_tasks t WHERE t.conversation_id=c.id AND t.state='in_progress'))`, channel)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

// cursor is how far a bot was read.
func (s Store) cursor(ctx context.Context, channel, bot string) (at int64, err error) {
	err = s.Pool.QueryRow(ctx, `SELECT at FROM messenger_cursor WHERE channel=$1 AND bot=$2`, channel, bot).Scan(&at)
	if errors.Is(err, pgx.ErrNoRows) {
		err = nil
	}
	return at, err
}

func (s Store) setCursor(ctx context.Context, channel, bot string, at int64, trouble string) error {
	_, err := s.Pool.Exec(ctx, `INSERT INTO messenger_cursor (channel, bot, at, error) VALUES ($1,$2,$3,$4)
		ON CONFLICT (channel) DO UPDATE SET bot=$2, at=$3, error=$4`, channel, bot, at, trouble)
	return err
}

// Trouble is why a channel cannot be read at the moment, empty when it can.
func (s Store) Trouble(ctx context.Context, channel, bot string) (why string, err error) {
	err = s.Pool.QueryRow(ctx, `SELECT error FROM messenger_cursor WHERE channel=$1 AND bot=$2`, channel, bot).Scan(&why)
	if errors.Is(err, pgx.ErrNoRows) {
		err = nil
	}
	return why, err
}
