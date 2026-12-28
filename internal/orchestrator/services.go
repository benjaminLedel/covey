package orchestrator

import (
	"context"
	"slices"
	"strings"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/daemon"
	"covey/internal/observability"
	"covey/internal/sandbox"
)

// The agent brings up the services its project needs (spec/16, #121).
//
// This is the half that makes the mechanism usable rather than merely correct.
// A declaration typed by a manager assumes somebody knew, before the run, which
// database this project wants. For a QA agent accepting merge requests across
// several projects that assumption is wrong on the second project — and the
// answer has been in the repository all along, in its own `docker-compose.yml`.
//
// So the agent reads that file (it is in the checkout it has just made, on the
// machine only it can see) and sends the CONTENT. The control plane parses the
// subset that may run beside a sandbox, asks the organisation's allowlist, and
// tells the host holding this sandbox to bring up what is left.
//
// Three lines are drawn deliberately:
//
//   - The file is READ, never executed. `docker compose up` on a runner would
//     mean the project decides what runs on somebody else's machine.
//   - The agent does not choose IMAGES, it chooses among images the
//     organisation has allowed. That is what makes the whole thing safe to
//     hand over: the privileged act is extending the allowlist, not naming a
//     reference.
//   - Partial is normal here, and it is the difference from the declared set at
//     the wake. A compose file legitimately contains services that must not run
//     beside a sandbox — the project's own application above all, which the
//     agent builds INSIDE its sandbox. Refusing the file because of it would
//     make the mechanism useless for the files it exists for. So it starts what
//     it may and reports the rest, service by service, with the reason.

// serviceResult is what the agent gets back. Three lists, because the three
// mean different things to it: what it may now talk to, what this file does not
// offer it, and what its organisation does not allow. Only the third is
// somebody else's decision to change.
//
// Provisioning names what is still coming up (#603): an image that has to be
// pulled takes longer than a request may, so the answer is then that, and the
// same call again brings the three lists.
type serviceResult struct {
	State        string   `json:"state"` // ready | provisioning
	Provisioning []string `json:"provisioning,omitempty"`
	Notice       string   `json:"notice,omitempty"`

	Started []sandbox.ServiceRun  `json:"started"`
	Skipped []sandbox.ComposeSkip `json:"skipped,omitempty"`
	Refused []serviceRefusal      `json:"refused,omitempty"`
}

type serviceRefusal struct {
	Name   string `json:"name"`
	Image  string `json:"image"`
	Reason string `json:"reason"`
}

// servicesGrace is how long a call waits for its services. Shorter than the 30 s
// the daemon waits for an answer.
const servicesGrace = 20 * time.Second

// provision is one request for services under way beside a sandbox, or finished
// and not yet reported. The fields after done are read once it is closed.
type provision struct {
	key     string
	names   []string
	skipped []sandbox.ComposeSkip
	refused []serviceRefusal
	done    chan struct{}
	started []sandbox.ServiceRun
	err     error
}

func (p *provision) running() bool {
	select {
	case <-p.done:
		return false
	default:
		return true
	}
}

// provisionOf is what is under way for an agent, or finished and unreported.
func (o *Orchestrator) provisionOf(agentID uuid.UUID) *provision {
	o.mu.Lock()
	defer o.mu.Unlock()
	if s := o.sessions[agentID]; s != nil {
		return s.provision
	}
	return nil
}

// awaitServices waits a little for a request and reports what came of it, or
// that it is not finished. A result is reported once.
func (o *Orchestrator) awaitServices(
	ctx context.Context, agentID uuid.UUID, p *provision,
	ok func(any) daemon.InjectHiring, fail func(string, ...any) daemon.InjectHiring,
) daemon.InjectHiring {
	grace := o.ServicesGrace
	if grace <= 0 {
		grace = servicesGrace
	}
	t := time.NewTimer(grace)
	defer t.Stop()
	select {
	case <-p.done:
	case <-ctx.Done():
		return fail("%v", ctx.Err())
	case <-t.C:
		return ok(serviceResult{State: "provisioning", Provisioning: p.names, Started: []sandbox.ServiceRun{},
			Notice: "still coming up, an image can take minutes to arrive. Go on with something else and call covey/start_services " +
				"again without parameters: it says when they are there, or why not. Nothing is started twice."})
	}
	o.mu.Lock()
	if s := o.sessions[agentID]; s != nil && s.provision == p {
		s.provision = nil
	}
	o.mu.Unlock()
	if p.err != nil {
		return fail("%v", p.err)
	}
	return ok(serviceResult{State: "ready", Started: p.started, Skipped: p.skipped, Refused: p.refused})
}

// startServices serves covey/start_services.
func (o *Orchestrator) startServices(
	ctx context.Context, agent agents.Agent, taskID uuid.UUID, req daemon.RequestHiring,
	ok func(any) daemon.InjectHiring, fail func(string, ...any) daemon.InjectHiring,
) daemon.InjectHiring {
	raw := strings.TrimSpace(req.Compose)
	key := raw + "\x00" + strings.Join(req.Only, "\x00")
	// One request at a time beside a sandbox: while one is under way, every
	// call reports that one instead of starting something again.
	if p := o.provisionOf(agent.ID); p != nil && (raw == "" || p.key == key || p.running()) {
		return o.awaitServices(ctx, agent.ID, p, ok, fail)
	}
	if raw == "" {
		return fail("send the content of the project's docker-compose.yml as `compose` — read it out of your checkout")
	}
	parsed, err := sandbox.ParseCompose([]byte(raw))
	if err != nil {
		return fail("%v", err)
	}

	wanted := parsed.Services
	skipped := parsed.Skipped
	// An agent that only wants the database says so. The ones it did not ask
	// for are reported as skipped rather than silently dropped — otherwise a
	// typo in the filter looks like a compose file that does not contain what
	// it plainly contains.
	if len(req.Only) > 0 {
		var keep []sandbox.Service
		for _, svc := range wanted {
			if slices.Contains(req.Only, svc.Name) {
				keep = append(keep, svc)
				continue
			}
			skipped = append(skipped, sandbox.ComposeSkip{
				Name: svc.Name, Reason: "you did not ask for it (`only`)",
			})
		}
		wanted = keep
	}

	// The organisation's allowlist. Per service, not for the whole file: see
	// the note above about partial being normal here.
	var allowed []sandbox.Service
	var refused []serviceRefusal
	if o.Workplaces != nil {
		patterns, err := o.Workplaces.ServicePatterns(ctx, agent.OrgID)
		if err != nil {
			return fail("the organisation's allowlist is not readable: %v", err)
		}
		for _, svc := range wanted {
			if sandbox.ImageAllowed(patterns, svc.Image) {
				allowed = append(allowed, svc)
				continue
			}
			// The remedy travels with the refusal — but to the HUMAN, not to
			// the agent: it cannot add the pattern itself, and telling it how
			// would only invite it to try.
			refused = append(refused, serviceRefusal{
				Name:  svc.Name,
				Image: svc.Image,
				Reason: "this organisation does not allow the image " + svc.Image +
					" beside a sandbox. Somebody with administrative rights has to allow it; " +
					"report it and carry on without this service, or say that you cannot.",
			})
		}
	} else {
		allowed = wanted
	}

	if len(allowed) == 0 {
		o.recordServiceRequest(ctx, agent, taskID, "started", nil, refused, nil)
		return ok(serviceResult{State: "ready", Skipped: skipped, Refused: refused})
	}
	p := &provision{key: key, skipped: skipped, refused: refused, done: make(chan struct{})}
	for _, svc := range allowed {
		p.names = append(p.names, svc.Name)
	}
	o.mu.Lock()
	s := o.sessions[agent.ID]
	if s == nil {
		o.mu.Unlock()
		return fail("this sandbox cannot take services while it runs")
	}
	starter, canStart := s.sandbox.(ServiceStarter)
	if !canStart {
		o.mu.Unlock()
		return fail("this sandbox cannot take services while it runs")
	}
	if cur := s.provision; cur != nil && cur.running() {
		o.mu.Unlock()
		return o.awaitServices(ctx, agent.ID, cur, ok, fail)
	}
	s.provision = p
	bg := o.base()
	o.mu.Unlock()

	// Beside the call, and not on its context: the host goes on with what it
	// was asked for, whoever is still waiting for the answer. How long it may
	// take is bounded where the host is asked.
	go func() {
		defer close(p.done)
		p.started, p.err = starter.StartServices(bg, allowed)
		if p.err != nil {
			// Recorded even in failure: an agent that could not get its
			// database is the most common reason for a run that reads like the
			// project is broken.
			o.recordServiceRequest(bg, agent, taskID, "failed", nil, refused, p.err)
			return
		}
		o.mu.Lock()
		s.services = append(s.services, p.started...)
		o.mu.Unlock()
		o.recordServiceRequest(bg, agent, taskID, "started", p.started, refused, nil)
	}()
	return o.awaitServices(ctx, agent.ID, p, ok, fail)
}

// recordServiceRequest writes what the agent asked for and what came of it —
// against the TASK, because this happened during a run and belongs to it.
func (o *Orchestrator) recordServiceRequest(
	ctx context.Context, agent agents.Agent, taskID uuid.UUID, status string,
	started []sandbox.ServiceRun, refused []serviceRefusal, err error,
) {
	if o.Obs == nil {
		return
	}
	payload := map[string]any{"status": status, "source": "compose"}
	if len(started) > 0 {
		payload["services"] = started
	}
	if len(refused) > 0 {
		payload["refused"] = refused
	}
	if err != nil {
		payload["error"] = err.Error()
	}
	_ = o.Obs.Record(ctx, agent.OrgID, agent.ID, &taskID, observability.KindService, payload)
}

// mayStartServices: the scope that unlocks this, and nothing else. Deliberately
// not `agents:write` — that one lets an agent draft colleagues, and a QA agent
// that wants a database has no business with it.
func (o *Orchestrator) mayStartServices(ctx context.Context, agent agents.Agent) bool {
	return o.mayUsecovey(ctx, agent, scopeServices)
}
