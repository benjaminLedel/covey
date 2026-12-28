package orchestrator

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/backlog"
	"covey/internal/daemon"
	"covey/internal/observability"
	"covey/internal/secrets"
)

// brokerLogin hands out the login an agent has for the site its browser is on
// (#961). The site is the browser's word, not the agent's, and there is no
// wildcard: a login for one host is none for its neighbour. What is recorded
// is the site and the outcome.
func (o *Orchestrator) brokerLogin(ctx context.Context, agent agents.Agent, taskID uuid.UUID, req daemon.RequestLogin) daemon.InjectLogin {
	out := daemon.InjectLogin{RequestID: req.RequestID}
	record := func() {
		e := map[string]any{"system": "login:" + out.Site, "granted": out.Granted}
		if out.Reason != "" {
			e["reason"] = out.Reason
		}
		if err := o.Obs.Record(ctx, agent.OrgID, agent.ID, &taskID, observability.KindCredential, e); err != nil {
			o.Log.Error("login not recorded", "agent", agent.ID, "err", err)
		}
	}
	site, err := secrets.CleanSite(req.Site)
	if err != nil {
		out.Reason = err.Error()
		return out
	}
	out.Site = site
	// The grant and the switch are asked again here: the action was allowed
	// before, but this is where the value leaves the store.
	if ok, err := o.Registry.HasAccess(ctx, agent.ID, "browser", ""); err != nil || !ok {
		out.Reason = "the agent has no access to the browser"
		record()
		return out
	}
	if reason := o.selfStartedRefuses(ctx, agent, taskID, "browser:login", ""); reason != "" {
		out.Reason = reason
		record()
		return out
	}
	v, err := o.Secrets.Resolve(ctx, agent.OrgID, agent.ID, secrets.LoginKey(site))
	if errors.Is(err, secrets.ErrNotFound) {
		out.Missing, out.Reason = true, "no login is stored for "+site
		record()
		return out
	}
	var l secrets.Login
	if err == nil {
		l, err = secrets.OpenLogin(v)
	}
	if err != nil {
		o.Log.Error("login not readable", "agent", agent.ID, "site", site, "err", err)
		out.Reason = "the stored login could not be read"
		record()
		return out
	}
	if req.Code {
		if out.Code, err = l.Code(time.Now()); err != nil {
			out.Reason = err.Error()
			record()
			return out
		}
	} else {
		out.Username, out.Password = l.Username, l.Password
	}
	out.Granted = true
	record()
	return out
}

// LoginStored wakes the tasks of an agent that waited for the login of a site
// and says how many there were.
func (o *Orchestrator) LoginStored(ctx context.Context, agent agents.Agent, site, who string) (int, error) {
	ids, err := o.Backlog.BlockedOn(ctx, agent.ID, secrets.LoginWait+site)
	if err != nil {
		return 0, err
	}
	n := 0
	for _, id := range ids {
		_, err := o.Backlog.Answer(ctx, id, who, who+" stored a login for "+site+". "+
			"Open the sign-in page again if it is not open any more, and call browser/login.")
		if errors.Is(err, backlog.ErrInvalidTransition) {
			continue // moved on meanwhile
		}
		if err != nil {
			return n, err
		}
		n++
		o.publishTask(id, agent)
	}
	return n, nil
}
