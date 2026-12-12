package orchestrator

import (
	"context"
	"fmt"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/daemon"
	"covey/internal/guardrails"
	"covey/internal/observability"
)

// budgetWarnShare is the share of a cap at which the supervisor hears about
// it, so that the pause is not the first sign (#781).
const budgetWarnShare = 0.8

// budgetCheck is one cap with the spend of its own period.
type budgetCheck struct {
	cap   guardrails.BudgetCap
	spent float64
}

// budgetOutcome is what the caps say about an agent right now.
type budgetOutcome struct {
	// exceeded is the cap that pauses the agent; nil while every cap holds.
	exceeded *budgetCheck
	// until is when the pause lifts: the latest end among the exceeded caps'
	// periods. nil when a lifetime cap is among them — that one never
	// renews, so the pause stays until somebody acts.
	until *time.Time
	// warn is the cap closest to its limit once it is past budgetWarnShare;
	// only set while nothing is exceeded.
	warn *budgetCheck
}

// judgeBudget decides from the caps and their spend, without touching
// anything. All exceeded caps count for the end of the pause: with 50 a month
// and 400 in total both used up, the new month brings nothing back.
func judgeBudget(checks []budgetCheck, now time.Time) budgetOutcome {
	var out budgetOutcome
	lifetime := false
	var latest time.Time
	for i := range checks {
		c := &checks[i]
		if c.cap.USD <= 0 {
			continue
		}
		if c.spent >= c.cap.USD {
			if out.exceeded == nil || c.cap.Period == guardrails.BudgetLifetime {
				out.exceeded = c
			}
			end := guardrails.PeriodEnd(c.cap.Period, now)
			if end.IsZero() {
				lifetime = true
			} else if end.After(latest) {
				latest = end
			}
			continue
		}
		if c.spent >= budgetWarnShare*c.cap.USD &&
			(out.warn == nil || c.spent/c.cap.USD > out.warn.spent/out.warn.cap.USD) {
			out.warn = c
		}
	}
	if out.exceeded == nil {
		return out
	}
	out.warn = nil
	if !lifetime {
		out.until = &latest
	}
	return out
}

// budgetCaps collects the caps that apply to an agent: its own budget field
// and the budget_limit guard rails.
func (o *Orchestrator) budgetCaps(ctx context.Context, agent agents.Agent) []guardrails.BudgetCap {
	var caps []guardrails.BudgetCap
	if agent.BudgetUSD > 0 {
		period, ok := guardrails.NormalizeBudgetPeriod(agent.BudgetPeriod)
		if !ok {
			period = guardrails.BudgetLifetime
		}
		caps = append(caps, guardrails.BudgetCap{USD: agent.BudgetUSD, Period: period})
	}
	if rules, err := o.Rails.List(ctx, agent.OrgID); err == nil {
		caps = append(caps, guardrails.BudgetCaps(rules, agent.ID)...)
	}
	return caps
}

// measureBudget pairs each cap with the spend of its period. A cap whose
// spend cannot be read is left out: the next cost event asks again, and a
// database hiccup must not pause an agent that is within its budget.
func (o *Orchestrator) measureBudget(ctx context.Context, agentID uuid.UUID, caps []guardrails.BudgetCap, now time.Time) []budgetCheck {
	spent := map[string]float64{}
	var out []budgetCheck
	for _, c := range caps {
		v, ok := spent[c.Period]
		if !ok {
			var err error
			if v, err = o.Obs.CostSince(ctx, agentID, guardrails.PeriodStart(c.Period, now)); err != nil {
				continue
			}
			spent[c.Period] = v
		}
		out = append(out, budgetCheck{cap: c, spent: v})
	}
	return out
}

// enforceBudget checks the budget caps (agent field + budget_limit guard
// rails), each against the spend of its own period. Exceeding one pauses the
// agent (fail-closed) and stops the run; nearing one warns once per period.
func (o *Orchestrator) enforceBudget(ctx context.Context, agent agents.Agent, link DaemonLink, taskID uuid.UUID, s *session) error {
	now := time.Now()
	caps := o.budgetCaps(ctx, agent)
	checks := o.measureBudget(ctx, agent.ID, caps, now)
	if c, ok := o.ownerBudget(ctx, agent, now); ok {
		checks = append(checks, c)
	}
	if len(checks) == 0 {
		return nil
	}
	verdict := judgeBudget(checks, now)
	if w := verdict.warn; w != nil {
		key := fmt.Sprintf("%s|%g", guardrails.PeriodKey(w.cap.Period, now), w.cap.USD)
		if first, err := o.Registry.MarkBudgetWarned(ctx, agent.ID, key); err == nil && first {
			o.notifyBudgetWarning(ctx, agent, w.spent, w.cap)
		}
	}
	hit := verdict.exceeded
	if hit == nil {
		return nil
	}
	payload := map[string]any{"rule": "budget_limit", "limit_usd": hit.cap.USD, "spent_usd": hit.spent,
		"period": hit.cap.Period, "action": "agent paused"}
	if verdict.until != nil {
		payload["paused_until"] = verdict.until.UTC().Format(time.RFC3339)
	}
	_ = o.Obs.Record(ctx, agent.OrgID, agent.ID, &taskID, observability.KindGuardrail, payload)
	_ = o.Registry.PauseForBudget(ctx, agent.ID, verdict.until)
	s.killed = true
	_, _ = o.Backlog.Reopen(ctx, taskID, "budget exceeded — agent paused")
	_ = o.sendMsg(ctx, link, daemon.TypeKill, map[string]string{"reason": "budget"})
	o.notifyBudget(ctx, agent, hit.spent, hit.cap, verdict.until)
	return fmt.Errorf("%w (%.4f ≥ %.4f USD, %s)", errBudgetExceeded, hit.spent, hit.cap.USD, hit.cap.Period)
}

// resumeBudgetPaused lifts the budget pauses whose period has ended. Run from
// the tick: the month turns over whether or not a cost event comes along.
func (o *Orchestrator) resumeBudgetPaused(ctx context.Context) {
	resumed, err := o.Registry.ResumeBudgetPaused(ctx, time.Now())
	if err != nil {
		o.Log.Warn("budget resume", "err", err)
		return
	}
	for _, a := range resumed {
		_ = o.Obs.Record(ctx, a.OrgID, a.ID, nil, observability.KindLifecycle,
			map[string]string{"status": "sleeping", "reason": "budget period renewed"})
		o.events.Publish(Event{Type: "agent_status", AgentID: a.ID.String(), OrgID: a.OrgID,
			Data: map[string]string{"status": "sleeping"}})
		o.Log.Info("budget period renewed, agent resumed", "agent", a.ID)
		o.EnsureRunning(a.ID)
	}
}

// ownerBudget is the monthly budget an organisation gives each person for
// their private agents (FR-004, organizations.private_agent_budget_usd): one
// cap over all of the owner's private agents together, so that a second
// agent is no way around the first one's limit. Only for a private agent with
// an owner, and only where the organisation set one.
func (o *Orchestrator) ownerBudget(ctx context.Context, agent agents.Agent, now time.Time) (budgetCheck, bool) {
	if o.Pool == nil || agent.OwnerID == nil || agent.Visibility != "private" {
		return budgetCheck{}, false
	}
	var usd float64
	if err := o.Pool.QueryRow(ctx, `SELECT private_agent_budget_usd::float8 FROM organizations WHERE id=$1`,
		agent.OrgID).Scan(&usd); err != nil || usd <= 0 {
		return budgetCheck{}, false
	}
	rows, err := o.Pool.Query(ctx, `SELECT id FROM agents WHERE org_id=$1 AND owner_id=$2 AND visibility='private'`,
		agent.OrgID, *agent.OwnerID)
	if err != nil {
		return budgetCheck{}, false
	}
	var ids []uuid.UUID
	for rows.Next() {
		var id uuid.UUID
		if rows.Scan(&id) == nil {
			ids = append(ids, id)
		}
	}
	rows.Close()
	since := guardrails.PeriodStart(guardrails.BudgetMonth, now)
	var spent float64
	for _, id := range ids {
		v, err := o.Obs.CostSince(ctx, id, since)
		if err != nil {
			// Unreadable: no verdict rather than a pause on a guess.
			return budgetCheck{}, false
		}
		spent += v
	}
	return budgetCheck{cap: guardrails.BudgetCap{USD: usd, Period: guardrails.BudgetMonth}, spent: spent}, true
}
