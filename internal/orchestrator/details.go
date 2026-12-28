package orchestrator

import (
	"context"
	"errors"
	"strings"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/backlog"
	"covey/internal/daemon"
	"covey/internal/details"
	"covey/internal/observability"
)

// brokerDetails hands out the details of the person who gave the task, as far
// as they agreed to it for this site (#962). Whose they are follows from the
// task alone. What is recorded is the site and which fields, never a value.
func (o *Orchestrator) brokerDetails(ctx context.Context, agent agents.Agent, taskID uuid.UUID, req daemon.RequestDetails) daemon.InjectDetails {
	out := daemon.InjectDetails{RequestID: req.RequestID}
	wish, err := details.NewWish(req.Site, req.Fields)
	if err != nil {
		out.Reason = err.Error()
		return out
	}
	var used []string
	defer func() {
		e := map[string]any{"system": "details:" + wish.Site, "granted": out.Granted, "asked": wish.Fields}
		if out.Granted {
			e["fields"] = used
		}
		if out.Reason != "" {
			e["reason"] = out.Reason
		}
		if err := o.Obs.Record(ctx, agent.OrgID, agent.ID, &taskID, observability.KindCredential, e); err != nil {
			o.Log.Error("use of personal details not recorded", "agent", agent.ID, "err", err)
		}
	}()
	refuse := func(reason string, err error) daemon.InjectDetails {
		if err != nil {
			o.Log.Error("personal details not handed out", "agent", agent.ID, "task", taskID, "err", err)
		}
		out.Reason = reason
		return out
	}
	if o.Details == nil {
		return refuse("personal details are not available here", nil)
	}
	if ok, err := o.Registry.HasAccess(ctx, agent.ID, "browser", ""); err != nil || !ok {
		return refuse("the agent has no access to the browser", err)
	}
	if reason := o.selfStartedRefuses(ctx, agent, taskID, "browser:fill_person", ""); reason != "" {
		return refuse(reason, nil)
	}
	account, reason, err := o.requesterAccount(ctx, agent, taskID)
	if reason != "" {
		return refuse(reason, err)
	}
	allowed, ok, err := o.Details.Agreed(ctx, account, agent.ID, taskID, wish)
	if err != nil {
		return refuse("the consent could not be read", err)
	}
	if !ok {
		out.Ask = details.Wait + wish.String()
		return refuse("the person has not agreed yet", nil)
	}
	d, err := o.Details.Get(ctx, account)
	if err != nil {
		return refuse("the details could not be read", err)
	}
	out.Values = map[string]string{}
	for _, f := range allowed {
		if v := d[f]; v != "" {
			out.Values[f] = v
			used = append(used, f)
		}
	}
	out.Granted = true
	return out
}

// requesterAccount is the login of the person the agent's task is for; reason
// says why there is none.
func (o *Orchestrator) requesterAccount(ctx context.Context, agent agents.Agent, taskID uuid.UUID) (uuid.UUID, string, error) {
	task, err := o.Backlog.Get(ctx, taskID)
	if err != nil || task.AgentID != agent.ID {
		return uuid.Nil, "the running task cannot be read", err
	}
	if task.RequestedBy == nil {
		return uuid.Nil, "nobody in particular gave this task, so there are no details to use", nil
	}
	account, err := o.Details.AccountOf(ctx, *task.RequestedBy)
	if err != nil {
		return uuid.Nil, "the person cannot be read", err
	}
	if account == uuid.Nil {
		return uuid.Nil, "the person who gave this task is no longer here", nil
	}
	return account, "", nil
}

// DetailsAgreed wakes a task that waited for the person's consent.
func (o *Orchestrator) DetailsAgreed(ctx context.Context, task backlog.Task, who string) error {
	agent, err := o.Registry.Get(ctx, task.AgentID)
	if err != nil {
		return err
	}
	if _, err := o.Backlog.Answer(ctx, task.ID, who, who+" agreed. Open the form again if it is not open any more, and call browser/fill_person."); err != nil {
		return err
	}
	o.publishTask(task.ID, agent)
	return nil
}

// detailsKey checks the key of a question for personal details: the card names
// the site and the fields, so they have to be some.
func detailsKey(key string) (string, error) {
	if !strings.HasPrefix(key, details.Wait) {
		return "", errors.New("not a question for details")
	}
	w, ok := details.ParseWish(key)
	if !ok {
		return "", errors.New("not a question for details")
	}
	return details.Wait + w.String(), nil
}
