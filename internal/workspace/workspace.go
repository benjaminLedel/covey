// Package workspace is the personal workspace of an account (#948): an
// organisation with one member, working on the platform's model access.
//
// It is an organisation so that nothing had to learn a second kind of scope.
// What makes it personal is organizations.personal_account_id, and what
// follows from that is here: how it comes into being, what it may spend, how
// its sandboxes reach a model (gateway.go), and who may look into it.
package workspace

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"covey/internal/agents"
	"covey/internal/chat"
	"covey/internal/guardrails"
	"covey/internal/identity"
	"covey/internal/settings"
)

// Name is what the organisation is called in the database. The interfaces
// show a word of their own language instead (Membership.Personal).
const Name = "Personal workspace"

var (
	ErrNotFound = errors.New("workspace not found")
	ErrReason   = errors.New("looking into a workspace needs a reason of at least 10 characters")
)

// Stages seeds a new agent's board (*backlog.Store).
type Stages interface {
	SeedDefaultStages(ctx context.Context, agentID uuid.UUID) error
}

type Store struct {
	Pool     *pgxpool.Pool
	Settings *settings.Store
	Agents   *agents.Registry
	Stages   Stages
	Chat     *chat.Store
	Log      *slog.Logger
}

// Ensure gives the account its workspace if it has none, and the workspace its
// assistant. Called where somebody signs in or asks for their organisations;
// with everything in place it is one read.
//
// An account whose address is not confirmed gets none: until then it belongs
// to nobody in particular (org.loginFor).
//
// lang is the language of the page the person is on; empty: the account's.
func (s *Store) Ensure(ctx context.Context, accountID uuid.UUID, lang string) error {
	if s == nil || !s.Settings.PersonalOn(ctx) {
		return nil
	}
	var orgID *uuid.UUID
	var ready, verified, welcomed bool
	var email, name, hash, stored string
	err := s.Pool.QueryRow(ctx, `SELECT o.id, o.personal_ready_at IS NOT NULL, a.email_verified_at IS NOT NULL,
			o.personal_welcomed_at IS NOT NULL,
			a.email, COALESCE(NULLIF(a.display_name,''), a.email), a.password_hash, a.lang
		FROM accounts a LEFT JOIN organizations o ON o.personal_account_id = a.id
		WHERE a.id=$1`, accountID).Scan(&orgID, &ready, &verified, &welcomed, &email, &name, &hash, &stored)
	if errors.Is(err, pgx.ErrNoRows) {
		return ErrNotFound
	}
	if err != nil {
		return err
	}
	if ready && welcomed || !verified {
		return nil
	}
	if orgID == nil {
		if err := s.create(ctx, accountID, email, name, hash); err != nil {
			return fmt.Errorf("creating the workspace: %w", err)
		}
	}
	if lang == "" {
		lang = stored
	}
	if !ready {
		if err := s.furnish(ctx, accountID, lang); err != nil {
			return err
		}
	}
	return s.welcome(ctx, accountID, lang)
}

// welcome has the assistant write first, once per workspace (#950). It waits
// until the workspace may work: a question whose answer goes nowhere is worse
// than none. Where somebody has written already there is nothing to open.
func (s *Store) welcome(ctx context.Context, accountID uuid.UUID, lang string) error {
	if s.Chat == nil {
		return nil
	}
	var orgID, seat uuid.UUID
	var agent *uuid.UUID
	var name string
	var spoken bool
	err := s.Pool.QueryRow(ctx, `SELECT o.id, h.id, g.id, COALESCE(g.display_name,''),
			EXISTS (SELECT 1 FROM conversation_messages m WHERE m.org_id=o.id)
		FROM organizations o JOIN humans h ON h.org_id=o.id AND h.account_id=$1
		LEFT JOIN LATERAL (SELECT id, display_name FROM agents WHERE org_id=o.id ORDER BY created_at LIMIT 1) g ON true
		WHERE o.personal_account_id=$1 AND o.personal_ready_at IS NOT NULL AND o.personal_welcomed_at IS NULL`,
		accountID).Scan(&orgID, &seat, &agent, &name, &spoken)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	if agent != nil && !spoken {
		al, err := s.Allowance(ctx, orgID)
		if err != nil {
			return err
		}
		if !al.Open() {
			return nil
		}
		conv, err := s.Chat.Direct(ctx, orgID, chat.Agent(*agent), chat.Human(seat), nil)
		if err != nil {
			return err
		}
		text, answers := welcome(lang, name)
		// The id is the workspace's, so that two sign-ins at once write once.
		if _, _, err := s.Chat.Post(ctx, chat.Message{
			ID: uuid.NewSHA1(orgID, []byte("welcome")), ConversationID: conv,
			AuthorKind: chat.MemberAgent, AuthorID: agent, Text: text,
			Meta: chat.WithSuggestions(nil, answers),
		}); err != nil {
			return err
		}
	}
	_, err = s.Pool.Exec(ctx, `UPDATE organizations SET personal_welcomed_at=now() WHERE id=$1`, orgID)
	return err
}

func (s *Store) create(ctx context.Context, accountID uuid.UUID, email, name, hash string) error {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	// The setup is an organisation's, and closed from the start. The network is
	// open: there is no administrator who would release single addresses, and
	// the proxy still refuses everything that is not on the public internet.
	var orgID uuid.UUID
	err = tx.QueryRow(ctx, `INSERT INTO organizations
			(id, name, personal_account_id, setup_closed_at, personal_computers, egress_open, chat_config_proposals)
		VALUES ($1,$2,$3,now(),true,true,true)
		ON CONFLICT (personal_account_id) DO NOTHING RETURNING id`, uuid.New(), Name, accountID).Scan(&orgID)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil // somebody else was faster
	}
	if err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO egress_default_hosts (org_id, pattern, note)
		VALUES ($1, 'api.anthropic.com', 'LLM endpoint of the Claude runtime')`, orgID); err != nil {
		return err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO humans (id, org_id, account_id, email, display_name, password_hash, role)
		VALUES ($1,$2,$3,$4,$5,$6,$7)`, uuid.New(), orgID, accountID, email, name, hash, identity.RoleOrgAdmin); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// furnish hires the assistant, once per workspace.
func (s *Store) furnish(ctx context.Context, accountID uuid.UUID, lang string) (err error) {
	var orgID, seat uuid.UUID
	err = s.Pool.QueryRow(ctx, `UPDATE organizations o SET personal_ready_at=now()
		FROM humans h WHERE o.personal_account_id=$1 AND o.personal_ready_at IS NULL
			AND h.org_id=o.id AND h.account_id=$1
		RETURNING o.id, h.id`, accountID).Scan(&orgID, &seat)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	var made uuid.UUID
	defer func() {
		if err == nil {
			return
		}
		// Undone, so that the next sign-in tries again.
		bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		defer cancel()
		if made != uuid.Nil {
			_ = s.Agents.Delete(bg, orgID, made)
		}
		_, _ = s.Pool.Exec(bg, `UPDATE organizations SET personal_ready_at=NULL WHERE id=$1`, orgID)
	}()

	tpl := assistant(lang)
	name := agents.RollName(lang, tpl.title)
	a, err := s.Agents.CreateDraft(ctx, orgID, name.Slug, name.Name, agents.DefaultRuntime, &seat)
	if err != nil {
		return err
	}
	made = a.ID
	if err = s.Stages.SeedDefaultStages(ctx, a.ID); err != nil {
		return err
	}
	if _, err = s.Agents.UpdateProfile(ctx, orgID, a.ID, agents.ProfileUpdate{JobTitle: &tpl.title}); err != nil {
		return err
	}
	if err = s.Agents.SetSupervisor(ctx, a.ID, &seat); err != nil {
		return err
	}
	if _, err = s.Agents.SaveConfig(ctx, a.ID, tpl.files, &seat); err != nil {
		return err
	}
	return s.Agents.Hire(ctx, a.ID)
}

// Of answers whether an organisation is a personal workspace.
func (s *Store) Of(ctx context.Context, orgID uuid.UUID) (bool, error) {
	if s == nil {
		return false, nil
	}
	var personal bool
	err := s.Pool.QueryRow(ctx, `SELECT personal_account_id IS NOT NULL FROM organizations WHERE id=$1`, orgID).Scan(&personal)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, nil
	}
	return personal, err
}

// Owner is the address of the account a workspace belongs to.
func (s *Store) Owner(ctx context.Context, orgID uuid.UUID) (email string, err error) {
	err = s.Pool.QueryRow(ctx, `SELECT a.email FROM organizations o JOIN accounts a ON a.id=o.personal_account_id
		WHERE o.id=$1`, orgID).Scan(&email)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", ErrNotFound
	}
	return email, err
}

// Allowance is what a workspace may still use this month.
type Allowance struct {
	// Enabled: the installation has workspaces switched on.
	Enabled bool `json:"enabled"`
	// Connected: the platform has a model access this workspace may use.
	Connected bool    `json:"connected"`
	LimitUSD  float64 `json:"limit_usd"`
	SpentUSD  float64 `json:"spent_usd"`
	// Full: the workspace is on the standard limit, and what all of those may
	// use together this month is used up (#1002).
	Full bool `json:"full"`
	// RenewsAt is the start of the next month.
	RenewsAt time.Time `json:"renews_at"`
}

// Open: a model call may be made.
func (a Allowance) Open() bool { return a.Enabled && a.Connected && !a.Full && a.SpentUSD < a.LimitUSD }

// Allowance reads what applies to one workspace. ErrNotFound for any other
// organisation.
func (s *Store) Allowance(ctx context.Context, orgID uuid.UUID) (Allowance, error) {
	a, _, err := s.AllowanceAndAccess(ctx, orgID)
	return a, err
}

// AllowanceAndAccess returns the same access used to decide Connected. A
// second lookup could pick up a different credential after a mode change.
func (s *Store) AllowanceAndAccess(ctx context.Context, orgID uuid.UUID) (Allowance, Access, error) {
	now := time.Now()
	a := Allowance{RenewsAt: guardrails.PeriodEnd(guardrails.BudgetMonth, now)}
	var account uuid.UUID
	var own *float64
	err := s.Pool.QueryRow(ctx, `SELECT o.personal_account_id, o.personal_limit_usd::float8,
			(SELECT COALESCE(SUM(u.usd),0)::float8 FROM workspace_model_usage u WHERE u.org_id=o.id AND u.created_at >= $2)
		FROM organizations o WHERE o.id=$1 AND o.personal_account_id IS NOT NULL`,
		orgID, guardrails.PeriodStart(guardrails.BudgetMonth, now)).Scan(&account, &own, &a.SpentUSD)
	if errors.Is(err, pgx.ErrNoRows) {
		return a, Access{}, ErrNotFound
	}
	if err != nil {
		return a, Access{}, err
	}
	a.Enabled = s.Settings.PersonalOn(ctx)
	access, connected, err := s.accessFor(ctx, account)
	if err != nil {
		return a, Access{}, err
	}
	a.Connected = connected
	if own != nil {
		a.LimitUSD = *own
		return a, access, nil
	}
	v, err := s.Settings.Get(ctx, settings.PersonalLimit)
	if err != nil {
		return a, Access{}, err
	}
	if a.LimitUSD, err = settings.ParseLimit(v); err != nil {
		return a, Access{}, err
	}
	total, err := s.Total(ctx)
	a.Full = total.Reached()
	return a, access, err
}

// Usage is what one model call consumed.
type Usage struct {
	Model                                   string
	Input, Output, CacheRead, CacheCreation int64
	USD                                     float64
}

// Book records a call against the workspace. agentID may be uuid.Nil: the
// control plane's own calls belong to no agent.
func (s *Store) Book(ctx context.Context, orgID, agentID uuid.UUID, u Usage) error {
	var agent *uuid.UUID
	if agentID != uuid.Nil {
		agent = &agentID
	}
	// An agent deleted while its last call ran must not cost the booking.
	_, err := s.Pool.Exec(ctx, `INSERT INTO workspace_model_usage
			(org_id, agent_id, model, input_tokens, output_tokens, cache_read_tokens, cache_creation_tokens, usd)
		VALUES ($1,(SELECT id FROM agents WHERE id=$2),$3,$4,$5,$6,$7,$8)`,
		orgID, agent, u.Model, u.Input, u.Output, u.CacheRead, u.CacheCreation, u.USD)
	return errors.Join(err, s.bookTotal(ctx, orgID, u.USD))
}

// Listed is a workspace as the operator sees it: whose, how much it used and
// how many agents, and nothing of what is in it.
type Listed struct {
	OrgID       uuid.UUID `json:"org_id"`
	AccountID   uuid.UUID `json:"account_id"`
	Email       string    `json:"email"`
	DisplayName string    `json:"display_name"`
	Agents      int       `json:"agents"`
	SpentUSD    float64   `json:"spent_usd"`
	// LimitUSD is the person's own limit; nil: the default applies.
	LimitUSD *float64 `json:"limit_usd"`
	// MaxAgents is the person's own number of agents; nil: the usual one.
	MaxAgents *int      `json:"max_agents"`
	CreatedAt time.Time `json:"created_at"`
	// What the person asked for and has no answer to yet (#1000).
	UpgradeAt   *time.Time `json:"upgrade_at,omitempty"`
	UpgradeNote string     `json:"upgrade_note,omitempty"`
	// OpenUntil: somebody is looking into it until then.
	OpenUntil *time.Time `json:"open_until,omitempty"`
}

func (s *Store) List(ctx context.Context) ([]Listed, error) {
	rows, err := s.Pool.Query(ctx, `SELECT o.id, a.id, a.email, a.display_name,
			(SELECT count(*) FROM agents g WHERE g.org_id=o.id),
			(SELECT COALESCE(SUM(u.usd),0)::float8 FROM workspace_model_usage u WHERE u.org_id=o.id AND u.created_at >= $1),
			o.personal_limit_usd::float8, o.personal_max_agents, o.created_at, o.personal_upgrade_at, o.personal_upgrade_note,
			(SELECT max(h.expires_at) FROM humans h WHERE h.org_id=o.id AND h.expires_at > now())
		FROM organizations o JOIN accounts a ON a.id=o.personal_account_id ORDER BY a.email`,
		guardrails.PeriodStart(guardrails.BudgetMonth, time.Now()))
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Listed{}
	for rows.Next() {
		var l Listed
		if err := rows.Scan(&l.OrgID, &l.AccountID, &l.Email, &l.DisplayName, &l.Agents, &l.SpentUSD,
			&l.LimitUSD, &l.MaxAgents, &l.CreatedAt, &l.UpgradeAt, &l.UpgradeNote, &l.OpenUntil); err != nil {
			return nil, err
		}
		out = append(out, l)
	}
	return out, rows.Err()
}

// SetLimit gives one workspace its own limit; nil returns it to the default.
// Either limit answers a request for more.
func (s *Store) SetLimit(ctx context.Context, orgID uuid.UUID, usd *float64) error {
	tag, err := s.Pool.Exec(ctx, `UPDATE organizations SET personal_limit_usd=$2, personal_upgrade_at=NULL, personal_upgrade_note=''
		WHERE id=$1 AND personal_account_id IS NOT NULL`, orgID, usd)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// --- looking in, in an emergency ---

// InspectionTTL is how long a look into a workspace lasts.
const InspectionTTL = time.Hour

// Inspection is one look into a workspace, as its owner reads it.
type Inspection struct {
	ID        uuid.UUID `json:"id"`
	Inspector string    `json:"inspector"`
	Reason    string    `json:"reason"`
	CreatedAt time.Time `json:"created_at"`
	ExpiresAt time.Time `json:"expires_at"`
}

// Inspect opens the workspace to an operator: a seat that reads, ends by
// itself, and leaves an entry its owner sees. The entry and the seat are one
// transaction, so there is no look without a record of it.
func (s *Store) Inspect(ctx context.Context, orgID, accountID uuid.UUID, reason string) (Inspection, error) {
	in := Inspection{ID: uuid.New(), Reason: strings.TrimSpace(reason)}
	if len([]rune(in.Reason)) < 10 {
		return in, ErrReason
	}
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return in, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	err = tx.QueryRow(ctx, `INSERT INTO workspace_inspections (id, org_id, account_id, inspector, reason, expires_at)
		SELECT $1, o.id, a.id, a.email, $4, now() + make_interval(secs => $5)
		FROM organizations o, accounts a
		WHERE o.id=$2 AND a.id=$3 AND o.personal_account_id IS NOT NULL AND o.personal_account_id <> a.id
		RETURNING inspector, created_at, expires_at`, in.ID, orgID, accountID, in.Reason, InspectionTTL.Seconds()).
		Scan(&in.Inspector, &in.CreatedAt, &in.ExpiresAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return in, ErrNotFound
	}
	if err != nil {
		return in, err
	}
	if _, err := tx.Exec(ctx, `INSERT INTO humans (id, org_id, account_id, email, display_name, password_hash, role, expires_at)
		SELECT $1, $2, a.id, a.email, COALESCE(NULLIF(a.display_name,''), a.email), a.password_hash, $4, $5
		FROM accounts a WHERE a.id=$3
		ON CONFLICT (org_id, account_id) DO UPDATE SET expires_at=EXCLUDED.expires_at
			WHERE humans.expires_at IS NOT NULL`,
		uuid.New(), orgID, accountID, identity.RoleAuditor, in.ExpiresAt); err != nil {
		return in, err
	}
	return in, tx.Commit(ctx)
}

// Inspections are the looks into a workspace, newest first.
func (s *Store) Inspections(ctx context.Context, orgID uuid.UUID) ([]Inspection, error) {
	rows, err := s.Pool.Query(ctx, `SELECT id, inspector, reason, created_at, expires_at
		FROM workspace_inspections WHERE org_id=$1 ORDER BY created_at DESC LIMIT 50`, orgID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Inspection{}
	for rows.Next() {
		var i Inspection
		if err := rows.Scan(&i.ID, &i.Inspector, &i.Reason, &i.CreatedAt, &i.ExpiresAt); err != nil {
			return nil, err
		}
		out = append(out, i)
	}
	return out, rows.Err()
}

// Leave ends an operator's look before its time.
func (s *Store) Leave(ctx context.Context, orgID, accountID uuid.UUID) error {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `UPDATE workspace_inspections SET expires_at=now()
		WHERE org_id=$1 AND account_id=$2 AND expires_at > now()`, orgID, accountID); err != nil {
		return err
	}
	if err := dropSeats(ctx, tx, `org_id=$1 AND account_id=$2 AND expires_at IS NOT NULL`, orgID, accountID); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// Sweep removes the seats whose time is over. They open nothing from that
// moment on (httpapi reads expires_at); this only clears them away.
func (s *Store) Sweep(ctx context.Context) error {
	tx, err := s.Pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if err := dropSeats(ctx, tx, `expires_at <= now()`); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// dropSeats deletes seats and moves the sessions that worked from them to the
// account's oldest lasting seat, as org.removeSeat does.
func dropSeats(ctx context.Context, tx pgx.Tx, where string, args ...any) error {
	if _, err := tx.Exec(ctx, `UPDATE http_sessions s SET human_id = (
			SELECT h.id FROM humans h JOIN organizations o ON o.id=h.org_id
			WHERE h.account_id=s.account_id AND h.expires_at IS NULL
			ORDER BY o.personal_account_id IS NOT NULL, h.created_at LIMIT 1)
		WHERE s.human_id IN (SELECT id FROM humans WHERE `+where+`)`, args...); err != nil {
		return err
	}
	_, err := tx.Exec(ctx, `DELETE FROM humans WHERE `+where, args...)
	return err
}
