package org

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// Invitations into an organisation (#1026). Unlike CreateHuman and AddMember
// nothing happens to a person until they accept.

// InvitationTTL is how long the link in the mail works.
const InvitationTTL = 7 * 24 * time.Hour

// maxInvitations bounds the open invitations of one organisation: each of them
// is a mail to an address nobody has checked.
const maxInvitations = 200

var (
	// ErrBadInvitation: unknown, expired, used or withdrawn. One error, so that
	// nobody can probe for the difference.
	ErrBadInvitation      = errors.New("this invitation is not valid (any more)")
	ErrTooManyInvitations = errors.New("too many open invitations — withdraw some first")
	// ErrUnconfirmedInvitee: an account whose address nobody has shown to be
	// theirs gets no seat.
	ErrUnconfirmedInvitee = errors.New("confirm the address of this account first")
)

// Invitation is an open one. OrgName and InvitedBy are what the invited person
// reads.
type Invitation struct {
	ID        uuid.UUID `json:"id"`
	OrgID     uuid.UUID `json:"org_id"`
	OrgName   string    `json:"org_name"`
	Email     string    `json:"email"`
	Role      string    `json:"role"`
	InvitedBy string    `json:"invited_by"`
	CreatedAt time.Time `json:"created_at"`
	ExpiresAt time.Time `json:"expires_at"`
}

const selectInvitation = `SELECT i.id, i.org_id, o.name, i.email, i.role, COALESCE(h.display_name, ''), i.created_at, i.expires_at
	FROM org_invitations i JOIN organizations o ON o.id=i.org_id LEFT JOIN humans h ON h.id=i.invited_by `

func scanInvitation(row pgx.Row) (Invitation, error) {
	var i Invitation
	err := row.Scan(&i.ID, &i.OrgID, &i.OrgName, &i.Email, &i.Role, &i.InvitedBy, &i.CreatedAt, &i.ExpiresAt)
	return i, err
}

func (s *Store) invitations(ctx context.Context, where string, arg any) ([]Invitation, error) {
	rows, err := s.pool.Query(ctx, selectInvitation+where+` ORDER BY i.created_at DESC`, arg)
	if err != nil {
		return nil, err
	}
	out, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (Invitation, error) { return scanInvitation(r) })
	if out == nil {
		out = []Invitation{}
	}
	return out, err
}

func hashInvitation(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

// Invite creates an invitation, or replaces the open one for the address, and
// hands the token to send. When send fails nothing is kept: an invitation
// nobody received is one nobody can accept.
func (s *Store) Invite(ctx context.Context, orgID, by uuid.UUID, email, role string, send func(Invitation, string) error) (Invitation, error) {
	email = strings.ToLower(strings.TrimSpace(email))
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return Invitation{}, err
	}
	token := base64.RawURLEncoding.EncodeToString(buf)

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Invitation{}, err
	}
	defer tx.Rollback(ctx)

	// The lock makes the count below hold against a second request.
	var personal bool
	err = tx.QueryRow(ctx, `SELECT personal_account_id IS NOT NULL FROM organizations WHERE id=$1 FOR UPDATE`, orgID).Scan(&personal)
	if errors.Is(err, pgx.ErrNoRows) || personal {
		return Invitation{}, ErrNotFound
	}
	if err != nil {
		return Invitation{}, err
	}
	var member bool
	var open int
	if err := tx.QueryRow(ctx, `SELECT
			EXISTS (SELECT 1 FROM humans h LEFT JOIN accounts a ON a.id=h.account_id WHERE h.org_id=$1 AND (h.email=$2 OR a.email=$2)),
			(SELECT count(*) FROM org_invitations WHERE org_id=$1 AND email<>$2 AND expires_at > now())`,
		orgID, email).Scan(&member, &open); err != nil {
		return Invitation{}, err
	}
	if member {
		return Invitation{}, ErrAlreadyMember
	}
	if open >= maxInvitations {
		return Invitation{}, ErrTooManyInvitations
	}
	id := uuid.New()
	// The deadline is the database's, as with account_tokens: it is compared
	// with the now() there.
	if _, err := tx.Exec(ctx, `INSERT INTO org_invitations (id, org_id, email, role, token_hash, invited_by, expires_at)
		VALUES ($1,$2,$3,$4,$5,$6, now() + make_interval(secs => $7))
		ON CONFLICT (org_id, email) DO UPDATE SET id=EXCLUDED.id, role=EXCLUDED.role, token_hash=EXCLUDED.token_hash,
			invited_by=EXCLUDED.invited_by, created_at=now(), expires_at=EXCLUDED.expires_at`,
		id, orgID, email, role, hashInvitation(token), by, InvitationTTL.Seconds()); err != nil {
		return Invitation{}, err
	}
	inv, err := scanInvitation(tx.QueryRow(ctx, selectInvitation+`WHERE i.id=$1`, id))
	if err != nil {
		return Invitation{}, err
	}
	if err := send(inv, token); err != nil {
		return Invitation{}, err
	}
	return inv, tx.Commit(ctx)
}

// Invitations lists what an organisation has open, the expired ones included:
// whoever invited has to see that nobody came.
func (s *Store) Invitations(ctx context.Context, orgID uuid.UUID) ([]Invitation, error) {
	return s.invitations(ctx, `WHERE i.org_id=$1`, orgID)
}

// Withdraw takes an open invitation back.
func (s *Store) Withdraw(ctx context.Context, orgID, id uuid.UUID) error {
	tag, err := s.pool.Exec(ctx, `DELETE FROM org_invitations WHERE id=$1 AND org_id=$2`, id, orgID)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// InvitationByToken is what the link leads to, without using it up.
func (s *Store) InvitationByToken(ctx context.Context, token string) (Invitation, error) {
	i, err := scanInvitation(s.pool.QueryRow(ctx, selectInvitation+`WHERE i.token_hash=$1 AND i.expires_at > now()`, hashInvitation(token)))
	if errors.Is(err, pgx.ErrNoRows) {
		return Invitation{}, ErrBadInvitation
	}
	return i, err
}

// forAccount: the invitations an account may answer without the link, those to
// its own address once that is confirmed.
const forAccount = `i.expires_at > now() AND i.email = (SELECT a.email FROM accounts a WHERE a.id=$1 AND a.email_verified_at IS NOT NULL)`

// InvitationsFor lists the open invitations to the address of an account.
func (s *Store) InvitationsFor(ctx context.Context, accountID uuid.UUID) ([]Invitation, error) {
	return s.invitations(ctx, `WHERE `+forAccount, accountID)
}

// AcceptByToken gives the account the seat the link stands for. The address of
// the account may be another one than the invited: whoever signs in with Apple
// can hide theirs, and the link was read in the invited mailbox.
func (s *Store) AcceptByToken(ctx context.Context, accountID uuid.UUID, token string) (Human, error) {
	return s.accept(ctx, accountID, `i.token_hash=$2 AND i.expires_at > now() AND $1::uuid IS NOT NULL`, hashInvitation(token))
}

// AcceptOwn is the same without the link, for the invited address only.
func (s *Store) AcceptOwn(ctx context.Context, accountID, id uuid.UUID) (Human, error) {
	return s.accept(ctx, accountID, `i.id=$2 AND `+forAccount, id)
}

func (s *Store) accept(ctx context.Context, accountID uuid.UUID, which string, arg any) (Human, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return Human{}, err
	}
	defer tx.Rollback(ctx)
	var confirmed bool
	err = tx.QueryRow(ctx, `SELECT email_verified_at IS NOT NULL FROM accounts WHERE id=$1`, accountID).Scan(&confirmed)
	if errors.Is(err, pgx.ErrNoRows) {
		return Human{}, ErrNotFound
	}
	if err != nil {
		return Human{}, err
	}
	if !confirmed {
		return Human{}, ErrUnconfirmedInvitee
	}
	// Deleting it is what makes it work once: of two clicks at the same moment
	// one finds no row.
	var orgID uuid.UUID
	var role string
	err = tx.QueryRow(ctx, `DELETE FROM org_invitations i WHERE `+which+` RETURNING i.org_id, i.role`, accountID, arg).Scan(&orgID, &role)
	if errors.Is(err, pgx.ErrNoRows) {
		return Human{}, ErrBadInvitation
	}
	if err != nil {
		return Human{}, err
	}
	h, err := addMemberIn(ctx, tx, orgID, accountID, role)
	if err != nil {
		return Human{}, err
	}
	return h, tx.Commit(ctx)
}

// Decline removes an invitation to the account's own address.
func (s *Store) Decline(ctx context.Context, accountID, id uuid.UUID) error {
	tag, err := s.pool.Exec(ctx, `DELETE FROM org_invitations i WHERE i.id=$2 AND `+forAccount, accountID, id)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrBadInvitation
	}
	return err
}
