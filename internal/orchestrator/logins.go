package orchestrator

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/backlog"
	"covey/internal/daemon"
	"covey/internal/mailbox"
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
		if req.New {
			e["new"] = true
		}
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
	subject := "browser:login"
	if req.New {
		subject = "browser:sign_up"
	}
	if reason := o.selfStartedRefuses(ctx, agent, taskID, subject, ""); reason != "" {
		out.Reason = reason
		record()
		return out
	}
	if req.New {
		l, reason, err := o.openAccount(ctx, agent, taskID, site, req.Name)
		if err != nil {
			o.Log.Error("no login for a new account", "agent", agent.ID, "site", site, "err", err)
		}
		if out.Reason = reason; reason == "" {
			out.Granted, out.New, out.Username, out.Password = true, true, l.Username, l.Password
		}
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

// openAccount is the login for an account the agent is about to open (#993).
// It is stored before the form is sent, so that no account exists whose
// password nobody has. A second call for the site gets the same password: the
// site refused the form, or it did not.
//
// An account binds whoever it is for, so a person has to have given the task.
func (o *Orchestrator) openAccount(ctx context.Context, agent agents.Agent, taskID uuid.UUID, site, name string) (secrets.Login, string, error) {
	task, err := o.Backlog.Get(ctx, taskID)
	if err != nil || task.AgentID != agent.ID {
		return secrets.Login{}, "the running task cannot be read", err
	}
	if task.RequestedBy == nil {
		return secrets.Login{}, "no person gave this task, so no account is opened in it; ask a person whether you may", nil
	}
	key, l := secrets.LoginKey(site), secrets.Login{Own: true, Password: secrets.NewPassword()}
	switch v, err := o.Secrets.Resolve(ctx, agent.OrgID, agent.ID, key); {
	case errors.Is(err, secrets.ErrNotFound):
	case err != nil:
		return secrets.Login{}, "the stored login could not be read", err
	default:
		have, err := secrets.OpenLogin(v)
		if err != nil {
			return secrets.Login{}, "the stored login could not be read", err
		}
		if !have.Own {
			return secrets.Login{}, "there is a login for " + site + " already; open the sign-in page and call browser/login", nil
		}
		l = have
	}
	was := l.Username
	if name = strings.TrimSpace(name); name != "" && len(name) <= 254 {
		l.Username = name
	}
	if l.Username == "" && o.Mailboxes != nil {
		box, err := o.Mailboxes.Get(ctx, agent.ID)
		if err != nil && !errors.Is(err, mailbox.ErrNone) {
			return secrets.Login{}, "the agent's own address could not be read", err
		}
		l.Username = box.Address
	}
	if l.Username == "" {
		return secrets.Login{}, "you have no e-mail address of your own; fill in the name or the address of the account first", nil
	}
	if l.Username == was {
		return l, "", nil
	}
	v, err := l.Seal()
	if err == nil {
		err = o.Secrets.PutAgent(ctx, agent.OrgID, agent.ID, key, v)
	}
	if err == nil {
		err = o.Secrets.MarkAgentSensitive(ctx, agent.OrgID, agent.ID, key)
	}
	if err != nil {
		return secrets.Login{}, "the login could not be stored, so no account was opened", err
	}
	return l, "", nil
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
