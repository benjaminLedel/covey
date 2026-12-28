// Package mailbox keeps the mail address of each agent (#984): which one it
// has, whose mail wakes it, and what came in. Reading and sending mail is the
// target system's (email, m365); this only knows that there is a mailbox.
package mailbox

import (
	"context"
	"errors"
	"net/mail"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"golang.org/x/net/publicsuffix"
)

// Wait is the beginning of the correlation key a task waits for mail with:
// "mail:ada@example.org" or "mail:example.org".
const Wait = "mail:"

var (
	ErrNone  = errors.New("this agent has no mail address")
	ErrTaken = errors.New("this address belongs to an agent already, or belonged to one that has left")
)

// Whose mail wakes the agent.
const (
	WakeKnown = "known"
	WakeAll   = "all"
	WakeOff   = "off"
)

// Mailbox is the address of one agent.
type Mailbox struct {
	AgentID   uuid.UUID  `json:"-"`
	OrgID     uuid.UUID  `json:"-"`
	Address   string     `json:"address"`
	System    string     `json:"system"`
	Automatic bool       `json:"automatic"`
	Wake      string     `json:"wake"`
	Cursor    string     `json:"-"`
	SeenAt    *time.Time `json:"seen_at,omitempty"`
	Error     string     `json:"error,omitempty"`
	CreatedAt time.Time  `json:"created_at"`
}

// Store keeps them.
type Store struct{ Pool *pgxpool.Pool }

// New returns the store.
func New(pool *pgxpool.Pool) *Store { return &Store{Pool: pool} }

const cols = "agent_id, org_id, address, system, automatic, wake, cursor, seen_at, error, created_at"

func scan(row pgx.CollectableRow) (m Mailbox, err error) {
	err = row.Scan(&m.AgentID, &m.OrgID, &m.Address, &m.System, &m.Automatic, &m.Wake, &m.Cursor, &m.SeenAt, &m.Error, &m.CreatedAt)
	return m, err
}

// Get is the agent's mailbox, ErrNone without one. A nil store has none.
func (s *Store) Get(ctx context.Context, agentID uuid.UUID) (Mailbox, error) {
	if s == nil {
		return Mailbox{}, ErrNone
	}
	rows, _ := s.Pool.Query(ctx, "SELECT "+cols+" FROM agent_mailboxes WHERE agent_id=$1", agentID)
	m, err := pgx.CollectExactlyOneRow(rows, scan)
	if errors.Is(err, pgx.ErrNoRows) {
		return m, ErrNone
	}
	return m, err
}

// Reserve takes an address covey is about to create an account for. It is the
// agent's from then on, also when creating the account fails.
func (s *Store) Reserve(ctx context.Context, address string, agentID uuid.UUID) error {
	var owner uuid.UUID
	err := s.Pool.QueryRow(ctx, `INSERT INTO mail_addresses (address, agent_id) VALUES (lower($1),$2)
		ON CONFLICT (address) DO UPDATE SET address=EXCLUDED.address RETURNING agent_id`, address, agentID).Scan(&owner)
	if err == nil && owner != agentID {
		return ErrTaken
	}
	return err
}

// Release gives a reserved address back that no account was created for.
func (s *Store) Release(ctx context.Context, address string, agentID uuid.UUID) error {
	_, err := s.Pool.Exec(ctx, "DELETE FROM mail_addresses WHERE address=lower($1) AND agent_id=$2", address, agentID)
	return err
}

// Put writes the agent's mailbox. A new address starts looking from now.
func (s *Store) Put(ctx context.Context, m Mailbox, by *uuid.UUID) error {
	if m.Wake == "" {
		m.Wake = WakeKnown
	}
	_, err := s.Pool.Exec(ctx, `INSERT INTO agent_mailboxes (agent_id, org_id, address, system, automatic, wake, created_by)
		VALUES ($1,$2,lower($3),$4,$5,$6,$7)
		ON CONFLICT (agent_id) DO UPDATE SET address=EXCLUDED.address, system=EXCLUDED.system, automatic=EXCLUDED.automatic,
			wake=EXCLUDED.wake, error='', looked_at=NULL, seen_at=NULL,
			cursor=CASE WHEN agent_mailboxes.address=EXCLUDED.address AND agent_mailboxes.system=EXCLUDED.system THEN agent_mailboxes.cursor ELSE '' END`,
		m.AgentID, m.OrgID, m.Address, m.System, m.Automatic, m.Wake, by)
	var pg *pgconn.PgError
	if errors.As(err, &pg) && pg.Code == "23505" {
		return ErrTaken
	}
	return err
}

// SetWake changes whose mail wakes the agent.
func (s *Store) SetWake(ctx context.Context, agentID uuid.UUID, wake string) error {
	if !slices.Contains([]string{WakeKnown, WakeAll, WakeOff}, wake) {
		return errors.New("wake is known, all or off")
	}
	tag, err := s.Pool.Exec(ctx, "UPDATE agent_mailboxes SET wake=$2 WHERE agent_id=$1", agentID, wake)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNone
	}
	return err
}

// Remove forgets the mailbox. The address stays taken.
func (s *Store) Remove(ctx context.Context, agentID uuid.UUID) error {
	_, err := s.Pool.Exec(ctx, "DELETE FROM agent_mailboxes WHERE agent_id=$1", agentID)
	return err
}

// ClaimDue takes the mailboxes whose turn it is: every, soon where a task waits
// for mail, and rarely where the last look failed. Agents that are switched
// off, on hold or not hired yet are left alone; their mail waits.
func (s *Store) ClaimDue(ctx context.Context, every, soon, failed time.Duration) ([]Mailbox, error) {
	rows, err := s.Pool.Query(ctx, `UPDATE agent_mailboxes m SET looked_at=now()
		FROM agents a WHERE a.id=m.agent_id AND NOT a.killed AND a.hired_at IS NOT NULL
		AND (a.budget_paused_until IS NULL OR a.budget_paused_until < now())
		AND (m.looked_at IS NULL OR m.looked_at < now() - make_interval(secs => CASE
			WHEN m.error <> '' THEN $3::float8
			WHEN EXISTS (SELECT 1 FROM backlog_tasks t WHERE t.agent_id=m.agent_id AND t.state='blocked'
				AND t.archived_at IS NULL AND t.correlation_key LIKE 'mail:%') THEN $2::float8
			ELSE $1::float8 END))
		RETURNING m.agent_id, m.org_id, m.address, m.system, m.automatic, m.wake, m.cursor, m.seen_at, m.error, m.created_at`,
		every.Seconds(), soon.Seconds(), failed.Seconds())
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scan)
}

// Looked keeps where the next look starts. The address guards against a
// mailbox that was exchanged meanwhile.
func (s *Store) Looked(ctx context.Context, m Mailbox, cursor, failure string) error {
	_, err := s.Pool.Exec(ctx, `UPDATE agent_mailboxes SET error=$4,
		cursor=CASE WHEN $4='' THEN $3 ELSE cursor END, seen_at=CASE WHEN $4='' THEN now() ELSE seen_at END
		WHERE agent_id=$1 AND address=$2`, m.AgentID, m.Address, cursor, failure)
	return err
}

// Arrival is one mail that came in.
type Arrival struct {
	Message  string
	Sender   string
	Subject  string
	Verified bool
}

// Arrive notes a mail; false means it was noted before.
func (s *Store) Arrive(ctx context.Context, agentID uuid.UUID, a Arrival) (bool, error) {
	tag, err := s.Pool.Exec(ctx, `INSERT INTO mail_arrivals (agent_id, message_id, sender, subject, verified)
		VALUES ($1,$2,$3,$4,$5) ON CONFLICT DO NOTHING`, agentID, a.Message, a.Sender, a.Subject, a.Verified)
	return err == nil && tag.RowsAffected() == 1, err
}

// Told marks a mail as passed on to a waiting task.
func (s *Store) Told(ctx context.Context, agentID uuid.UUID, message string) error {
	_, err := s.Pool.Exec(ctx, "UPDATE mail_arrivals SET told=TRUE WHERE agent_id=$1 AND message_id=$2", agentID, message)
	return err
}

// Untold lists what came in since a moment and no waiting task heard of,
// oldest first.
func (s *Store) Untold(ctx context.Context, agentID uuid.UUID, since time.Time) ([]Arrival, error) {
	rows, err := s.Pool.Query(ctx, `SELECT message_id, sender, subject, verified FROM mail_arrivals
		WHERE agent_id=$1 AND NOT told AND at >= $2 ORDER BY id`, agentID, since)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(r pgx.CollectableRow) (a Arrival, err error) {
		err = r.Scan(&a.Message, &a.Sender, &a.Subject, &a.Verified)
		return a, err
	})
}

// MayBecomeTask counts a mail as a task unless the hour is full: perSender of
// one sender, perHour altogether. Two agents that answer each other, and a
// stranger with a script, end here.
func (s *Store) MayBecomeTask(ctx context.Context, agentID uuid.UUID, a Arrival, perSender, perHour int) (bool, error) {
	tag, err := s.Pool.Exec(ctx, `UPDATE mail_arrivals SET task=TRUE WHERE agent_id=$1 AND message_id=$2
		AND (SELECT count(*) FROM mail_arrivals WHERE agent_id=$1 AND task AND at > now()-interval '1 hour') < $4
		AND (SELECT count(*) FROM mail_arrivals WHERE agent_id=$1 AND task AND sender=$3 AND at > now()-interval '1 hour') < $5`,
		agentID, a.Message, a.Sender, perHour, perSender)
	return err == nil && tag.RowsAffected() == 1, err
}

// Forget drops arrivals older than a day.
func (s *Store) Forget(ctx context.Context) error {
	_, err := s.Pool.Exec(ctx, "DELETE FROM mail_arrivals WHERE at < now()-interval '1 day'")
	return err
}

// Member is the person of the organisation behind an address.
func (s *Store) Member(ctx context.Context, orgID uuid.UUID, address string) (id uuid.UUID, name string, ok bool) {
	err := s.Pool.QueryRow(ctx, "SELECT id, display_name FROM humans WHERE org_id=$1 AND lower(email)=lower($2)", orgID, address).Scan(&id, &name)
	return id, name, err == nil
}

// Created counts the accounts covey created that agents still use: in one
// organisation, or in all personal workspaces for uuid.Nil.
func (s *Store) Created(ctx context.Context, orgID uuid.UUID) (n int, err error) {
	err = s.Pool.QueryRow(ctx, `SELECT count(*) FROM agent_mailboxes m JOIN organizations o ON o.id=m.org_id
		WHERE m.automatic AND (m.org_id=$1 OR ($1='00000000-0000-0000-0000-000000000000'::uuid AND o.personal_account_id IS NOT NULL))`, orgID).Scan(&n)
	return n, err
}

var localRe = regexp.MustCompile(`^[a-z0-9]([a-z0-9._-]{0,62}[a-z0-9])?$`)

// CleanLocal checks the part before the @ of an address covey creates.
func CleanLocal(s string) (string, error) {
	s = strings.ToLower(strings.TrimSpace(s))
	if !localRe.MatchString(s) || strings.Contains(s, "..") {
		return "", errors.New("the name before the @ is made of letters, digits, dots and hyphens")
	}
	if slices.Contains([]string{"postmaster", "abuse", "hostmaster", "webmaster", "admin", "administrator", "root", "security", "noc", "mailer-daemon"}, s) {
		return "", errors.New("this name is reserved for whoever runs the mail server")
	}
	return s, nil
}

// CleanAddress checks an address somebody entered.
func CleanAddress(s string) (string, error) {
	s = strings.ToLower(strings.TrimSpace(s))
	a, err := mail.ParseAddress(s)
	if err != nil || a.Address != s {
		return "", errors.New("that is not a mail address")
	}
	return s, nil
}

// CleanWait puts a correlation key for mail into one form: an address or a
// domain somebody can own, so that "mail:com" does not wake on everything.
func CleanWait(key string) (string, error) {
	who := strings.ToLower(strings.TrimPrefix(strings.TrimSpace(strings.TrimPrefix(key, Wait)), "@"))
	if strings.Contains(who, "@") {
		a, err := CleanAddress(who)
		return Wait + a, err
	}
	if s, icann := publicsuffix.PublicSuffix(who); !domainRe.MatchString(who) || (s == who && icann) {
		return "", errors.New("mail: is followed by an address or a domain")
	}
	return Wait + who, nil
}

// Matches says whether mail from sender is what a task with that key waits for.
func Matches(key, sender string) bool {
	who, sender := strings.TrimPrefix(key, Wait), strings.ToLower(sender)
	if strings.Contains(who, "@") {
		return who == sender
	}
	_, domain, _ := strings.Cut(sender, "@")
	return who != "" && (domain == who || strings.HasSuffix(domain, "."+who))
}

// Hosts are the host names a credential's endpoints name, for the allowlist of
// the agent's sandbox. A Microsoft mailbox names none and means Graph.
func Hosts(system, baseURL string) []string {
	var out []string
	for _, f := range strings.FieldsFunc(baseURL, func(r rune) bool { return r == ' ' || r == ';' || r == ',' }) {
		f = strings.TrimPrefix(strings.TrimPrefix(f, "graph="), "login=")
		if !strings.Contains(f, "://") {
			if system == "m365" {
				continue // the mailbox itself
			}
			f = "//" + f
		}
		if u, err := url.Parse(f); err == nil && u.Hostname() != "" && !slices.Contains(out, u.Hostname()) {
			out = append(out, u.Hostname())
		}
	}
	if system == "m365" && len(out) == 0 {
		out = []string{"graph.microsoft.com", "login.microsoftonline.com"}
	}
	return out
}
