package workspace

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"covey/internal/agents"
)

// UpgradeAgain is how long a request for more stands before the person may
// send another. Until then the operator has one mail and not twenty.
const UpgradeAgain = 7 * 24 * time.Hour

// MostAgents catches a slipped digit.
const MostAgents = 1000

// ErrUpgradeAsked: the request is on its way and has no answer yet.
var ErrUpgradeAsked = errors.New("your request is already on its way")

// Room is how many agents a workspace may have, and when its owner asked for
// more; nil when nothing is open.
func (s *Store) Room(ctx context.Context, orgID uuid.UUID) (room int, asked *time.Time, err error) {
	err = s.Pool.QueryRow(ctx, `SELECT COALESCE(personal_max_agents, $2), personal_upgrade_at
		FROM organizations WHERE id=$1 AND personal_account_id IS NOT NULL`,
		orgID, agents.MaxPersonalAgents).Scan(&room, &asked)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, nil, ErrNotFound
	}
	if asked != nil && time.Since(*asked) >= UpgradeAgain {
		asked = nil
	}
	return room, asked, err
}

// SetMaxAgents gives one workspace its own number of agents; nil returns it to
// the usual one. Agents beyond a lower number stay; only new ones are refused.
func (s *Store) SetMaxAgents(ctx context.Context, orgID uuid.UUID, n *int) error {
	tag, err := s.Pool.Exec(ctx, `UPDATE organizations
		SET personal_max_agents=$2, personal_upgrade_at=NULL, personal_upgrade_note=''
		WHERE id=$1 AND personal_account_id IS NOT NULL`, orgID, n)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrNotFound
	}
	return err
}

// AskUpgrade records the request and has send tell the operator. A mail that
// does not go out takes the record back: the person would otherwise wait for
// an answer to something nobody read. The claim comes first and holds no
// connection while the mail server is asked.
func (s *Store) AskUpgrade(ctx context.Context, orgID uuid.UUID, note string, send func() error) error {
	tag, err := s.Pool.Exec(ctx, `UPDATE organizations SET personal_upgrade_at=now(), personal_upgrade_note=$2
		WHERE id=$1 AND personal_account_id IS NOT NULL
			AND (personal_upgrade_at IS NULL OR personal_upgrade_at <= now() - make_interval(secs => $3))`,
		orgID, note, UpgradeAgain.Seconds())
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return ErrUpgradeAsked
	}
	if err := send(); err != nil {
		bg, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		defer cancel()
		_, _ = s.Pool.Exec(bg, `UPDATE organizations SET personal_upgrade_at=NULL, personal_upgrade_note='' WHERE id=$1`, orgID)
		return err
	}
	return nil
}
