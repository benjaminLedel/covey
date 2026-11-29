package guardrails

import (
	"encoding/json"
	"fmt"
	"time"

	"github.com/google/uuid"
)

// Budget periods (#781). A cap is measured against the cost of one period:
// the agent's whole history (lifetime) or the current calendar month.
//
// The month is a calendar month and not a rolling 30 days: an operator reads
// "at most N per month" against an invoice, and a rolling window has no date
// on which the allowance is whole again — a paused agent would come back a
// little at a time, whenever an old run drops out of the window.
const (
	BudgetLifetime = "lifetime"
	BudgetMonth    = "month"
)

// NormalizeBudgetPeriod maps the empty value to lifetime, the default that
// every cap had before periods existed. ok is false for an unknown period.
func NormalizeBudgetPeriod(p string) (string, bool) {
	switch p {
	case "", BudgetLifetime:
		return BudgetLifetime, true
	case BudgetMonth:
		return BudgetMonth, true
	}
	return "", false
}

// PeriodStart is the moment from which the costs of the period containing now
// count. The zero time for lifetime: everything counts.
//
// The month follows now's location. The control plane passes server time,
// the same clock a `täglich:` heartbeat runs on.
func PeriodStart(period string, now time.Time) time.Time {
	if period != BudgetMonth {
		return time.Time{}
	}
	return time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, now.Location())
}

// PeriodEnd is the moment the next period begins, and with it a fresh
// allowance. The zero time for lifetime: that period does not end.
func PeriodEnd(period string, now time.Time) time.Time {
	if period != BudgetMonth {
		return time.Time{}
	}
	return PeriodStart(period, now).AddDate(0, 1, 0)
}

// PeriodKey names the period containing now ("lifetime", "2026-11"). It is
// what remembers that a warning for this period has been sent.
func PeriodKey(period string, now time.Time) string {
	if period != BudgetMonth {
		return BudgetLifetime
	}
	return fmt.Sprintf("%04d-%02d", now.Year(), int(now.Month()))
}

// BudgetCap is one cost cap that applies to an agent, with the period it is
// measured over.
type BudgetCap struct {
	USD    float64 `json:"usd"`
	Period string  `json:"period"`
	// RuleID is the budget_limit rule the cap comes from; nil for the cap
	// in the agent's own budget field.
	RuleID *uuid.UUID `json:"rule_id,omitempty"`
}

type budgetParams struct {
	USD    float64 `json:"usd"`
	Period string  `json:"period"`
}

func parseBudgetParams(raw json.RawMessage) (budgetParams, error) {
	var p budgetParams
	if err := json.Unmarshal(raw, &p); err != nil || p.USD <= 0 {
		return p, fmt.Errorf("budget_limit needs params.usd > 0")
	}
	period, ok := NormalizeBudgetPeriod(p.Period)
	if !ok {
		return p, fmt.Errorf("budget_limit: params.period must be %q or %q", BudgetLifetime, BudgetMonth)
	}
	p.Period = period
	return p, nil
}

// BudgetCaps returns every enabled budget_limit rule that applies to the agent.
// Caps over different periods cannot be reduced to the smallest number — 50 a
// month and 400 in total are both in force — so each one is checked against
// the spend of its own period.
func BudgetCaps(rules []Rule, agentID uuid.UUID) []BudgetCap {
	var out []BudgetCap
	for i := range rules {
		r := &rules[i]
		if !r.Enabled || r.RuleType != RuleBudgetLimit {
			continue
		}
		if r.ScopeLevel == "agent" && (r.AgentID == nil || *r.AgentID != agentID) {
			continue
		}
		p, err := parseBudgetParams(r.Params)
		if err != nil {
			continue
		}
		id := r.ID
		out = append(out, BudgetCap{USD: p.USD, Period: p.Period, RuleID: &id})
	}
	return out
}

// BudgetLimit returns the tightest applicable cost cap (0 = none), whatever
// its period. For the rule tester; enforcement uses BudgetCaps.
func BudgetLimit(rules []Rule, agentID uuid.UUID) float64 {
	limit := 0.0
	for _, c := range BudgetCaps(rules, agentID) {
		if limit == 0 || c.USD < limit {
			limit = c.USD
		}
	}
	return limit
}
