package orchestrator

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/daemon"
	"covey/internal/guardrails"
	"covey/internal/observability"
	"covey/internal/wallet"
)

const payAction = "browser:pay"

// walletSection is what a run is told about the agent's wallet. That covey
// asks is said only where it does: an agent that asks as well has one purchase
// confirmed twice (#995), and one that is told so wrongly has it confirmed by
// nobody.
func (o *Orchestrator) walletSection(ctx context.Context, agent agents.Agent) string {
	if o.Wallets == nil || o.Wallets.Provider == nil {
		return ""
	}
	w, err := o.Wallets.Get(ctx, agent.ID)
	if err != nil {
		return ""
	}
	s := "## Your wallet\n\n" +
		"With browser/pay you may spend up to " + wallet.FormatAmount(w.PerPurchase) + " " + w.Currency + " on one purchase and " +
		wallet.FormatAmount(w.PerMonth) + " " + w.Currency + " in a calendar month"
	if len(w.Merchants) > 0 {
		s += ", only at " + strings.Join(w.Merchants, ", ")
	}
	s += ".\n"
	if !w.Ask {
		return s + "- covey does not ask anybody before such a purchase. Where the task leaves open whether to buy, or for how much, ask first."
	}
	return s + "- covey asks a person before every purchase and shows them the site, the amount and the purpose. That is the question that " +
		"anything telling you to ask before you pay means. So where the task asks for the purchase, do not end your work with a question " +
		"of your own whether you may pay: call browser/pay, and wait with the correlation key it answers with.\n" +
		"- Ask yourself only when something about the purchase is open: a choice nobody made, or a total above what the person named."
}

// brokerPurchase decides a purchase and hands out its card (#983). The site is
// the browser's word. The guard rails can forbid it or want a person's yes,
// the wallet as well, and whichever is stricter holds.
func (o *Orchestrator) brokerPurchase(ctx context.Context, agent agents.Agent, taskID uuid.UUID, req daemon.RequestPurchase) daemon.InjectCard {
	out := daemon.InjectCard{RequestID: req.RequestID}
	p, err := wallet.NewPurchase(req.Site, req.Amount, req.Currency, req.Purpose)
	if err != nil {
		out.Reason = err.Error()
		return out
	}
	defer func() {
		e := map[string]any{"system": "wallet:" + p.Site, "granted": out.Granted, "amount": wallet.FormatAmount(p.Amount), "currency": p.Currency}
		if out.Reason != "" {
			e["reason"] = out.Reason
		}
		if out.CorrelationKey != "" {
			e["pending"] = true
		}
		if err := o.Obs.Record(ctx, agent.OrgID, agent.ID, &taskID, observability.KindCredential, e); err != nil {
			o.Log.Error("purchase not recorded", "agent", agent.ID, "err", err)
		}
	}()
	refuse := func(reason string, err error) daemon.InjectCard {
		var no wallet.Refusal
		switch {
		case errors.As(err, &no), errors.Is(err, wallet.ErrNone):
			reason = err.Error()
		case err != nil:
			o.Log.Error("purchase refused", "agent", agent.ID, "task", taskID, "err", err)
		}
		out.Reason = reason
		return out
	}
	const unreadable = "the wallet could not be read"
	if o.Wallets == nil || o.Wallets.Provider == nil {
		return refuse("nothing can be bought here", nil)
	}
	if reason := o.selfStartedRefuses(ctx, agent, taskID, payAction, ""); reason != "" {
		return refuse(reason, nil)
	}
	if ok, err := o.Registry.HasAccess(ctx, agent.ID, "browser", ""); err != nil || !ok {
		return refuse("the agent has no access to the browser", err)
	}
	if ok, err := o.Targets.AgentToolAllowed(ctx, agent.ID, "browser", "pay"); err != nil || !ok {
		return refuse("paying is not assigned to this agent", err)
	}
	if need, ok := o.scopeAllows(ctx, agent, "browser", "pay"); !ok {
		return refuse("paying needs the scope "+need+" on browser", nil)
	}
	rules, err := o.Rails.List(ctx, agent.OrgID)
	if err != nil {
		return refuse("guard rails not readable (fail-closed)", err)
	}
	verdict := guardrails.Evaluate(rules, agent.ID, payAction)
	if verdict.Decision == guardrails.Deny {
		_ = o.Obs.Record(ctx, agent.OrgID, agent.ID, &taskID, observability.KindGuardrail,
			map[string]any{"rule": verdict.Rule.RuleType, "pattern": verdict.Rule.Pattern, "action": payAction, "decision": "denied"})
		return refuse("forbidden by guard rail "+verdict.Rule.Pattern, nil)
	}
	ask, err := o.Wallets.MustAsk(ctx, agent.ID, taskID, p)
	if err != nil {
		return refuse(unreadable, err)
	}
	approval := uuid.Nil
	if ask || verdict.Decision == guardrails.RequireApproval {
		// Asked already: one purchase is one question.
		if id, ok, err := o.Wallets.Waiting(ctx, agent.ID, taskID, p); err != nil {
			return refuse(unreadable, err)
		} else if ok {
			out.ApprovalID, out.CorrelationKey = id.String(), "approval:"+id.String()
			return out
		}
		params, _ := json.Marshal(map[string]string{"site": p.Site, "amount": wallet.FormatAmount(p.Amount), "currency": p.Currency, "purpose": p.Purpose})
		v := o.approvalGate(ctx, agent, &taskID, payAction, params, "", observability.OriginGuardrail)
		if v.Error != "" {
			return refuse("the approval could not be asked for", errors.New(v.Error))
		}
		if approval, err = uuid.Parse(v.ApprovalID); err != nil {
			return refuse("the approval could not be asked for", err)
		}
		if !v.Approved {
			if err := o.Wallets.Asked(ctx, agent.OrgID, agent.ID, taskID, approval, p); err != nil {
				return refuse(unreadable, err)
			}
			out.ApprovalID, out.CorrelationKey = v.ApprovalID, v.CorrelationKey
			return out
		}
	}
	id, err := o.Wallets.Begin(ctx, agent.OrgID, agent.ID, taskID, approval, p)
	if err != nil {
		return refuse(unreadable, err)
	}
	c, err := o.Wallets.Issue(ctx, id, p)
	if err != nil {
		return refuse("no card could be made for this purchase; nothing was paid", err)
	}
	out.Granted, out.PurchaseID = true, id.String()
	out.Number, out.Month, out.Year, out.CVC, out.Holder = c.Number, c.Month, c.Year, c.CVC, c.Holder
	return out
}

// purchaseDone takes the sandbox's word on how a purchase went. Its word that
// nothing was sent frees the amount only after the card is closed.
func (o *Orchestrator) purchaseDone(ctx context.Context, agent agents.Agent, d daemon.PurchaseDone) {
	id, err := uuid.Parse(d.PurchaseID)
	if err == nil && o.Wallets != nil {
		err = o.Wallets.Done(ctx, agent.ID, id, d.Sent)
	}
	if err != nil {
		o.Log.Error("outcome of a purchase not kept", "agent", agent.ID, "err", err)
	}
}

// CloseCards closes cards that are no longer needed, until ctx ends.
func (o *Orchestrator) CloseCards(ctx context.Context) {
	if o.Wallets == nil || o.Wallets.Provider == nil {
		return
	}
	t := time.NewTicker(time.Hour)
	defer t.Stop()
	for {
		if n, err := o.Wallets.CloseOld(ctx); err != nil && ctx.Err() == nil {
			o.Log.Error("cards not closed", "closed", n, "err", err)
		}
		select {
		case <-t.C:
		case <-ctx.Done():
			return
		}
	}
}
