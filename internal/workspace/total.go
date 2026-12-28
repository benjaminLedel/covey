package workspace

import (
	"context"
	"time"

	"github.com/google/uuid"

	"covey/internal/guardrails"
	"covey/internal/settings"
)

// Total is what the workspaces on the standard limit may use together in a
// month (#1002), and what they have used. One with a limit of its own is outside
// of it: the operator decided about that amount by itself.
type Total struct {
	// LimitUSD is nil while the operator has set none.
	LimitUSD *float64 `json:"limit_usd"`
	SpentUSD float64  `json:"spent_usd"`
}

// Reached: nothing more may be spent on the standard limit this month.
func (t Total) Reached() bool { return t.LimitUSD != nil && t.SpentUSD >= *t.LimitUSD }

func (s *Store) Total(ctx context.Context) (Total, error) {
	var t Total
	v, err := s.Settings.Get(ctx, settings.PersonalTotal)
	if err != nil {
		return t, err
	}
	if v != "" {
		limit, err := settings.ParseLimit(v)
		if err != nil {
			return t, err
		}
		t.LimitUSD = &limit
	}
	err = s.Pool.QueryRow(ctx, `SELECT COALESCE((SELECT usd FROM workspace_total_usage WHERE month=$1),0)::float8`,
		guardrails.PeriodKey(guardrails.BudgetMonth, time.Now())).Scan(&t.SpentUSD)
	return t, err
}

// bookTotal counts a call towards the total unless the workspace has a limit
// of its own. One deleted while its last call ran is counted.
func (s *Store) bookTotal(ctx context.Context, orgID uuid.UUID, usd float64) error {
	_, err := s.Pool.Exec(ctx, `INSERT INTO workspace_total_usage (month, usd)
		SELECT $1, $3::float8 WHERE NOT EXISTS (SELECT 1 FROM organizations WHERE id=$2 AND personal_limit_usd IS NOT NULL)
		ON CONFLICT (month) DO UPDATE SET usd = workspace_total_usage.usd + EXCLUDED.usd`,
		guardrails.PeriodKey(guardrails.BudgetMonth, time.Now()), orgID, usd)
	return err
}
