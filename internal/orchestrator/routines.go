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
)

/* What an agent repeats on its own account (covey/repeat, #957).

   A run knows only the routines of the conversation it works for, or those of
   none: another conversation's belong to the people in it. */

func (o *Orchestrator) routine(ctx context.Context, agent agents.Agent, taskID uuid.UUID, req daemon.RequestRoutine) daemon.InjectRoutine {
	fail := func(m string) daemon.InjectRoutine {
		return daemon.InjectRoutine{RequestID: req.RequestID, Error: m}
	}
	ok := func(rs ...backlog.Routine) daemon.InjectRoutine {
		out := daemon.InjectRoutine{RequestID: req.RequestID, OK: true}
		for _, r := range rs {
			out.Routines = append(out.Routines, daemon.Routine{Title: r.Title, Body: r.Body, Every: r.Rhythm,
				Next: backlog.ClockIn(r.NextAt, r.Zone).Format("Monday, 2006-01-02 15:04 (-07:00)")})
		}
		return out
	}
	task, err := o.Backlog.Get(ctx, taskID)
	if err != nil || task.AgentID != agent.ID {
		return fail("the running task cannot be read")
	}
	if task.OthersSpoke {
		// What somebody else had a hand in does not repeat in this person's name.
		task.RequestedBy = nil
	}
	if req.Action == "set" {
		if task.SelfStarted {
			return fail(selfStartedReason)
		}
		if reason := o.enforceRails(ctx, agent, taskID, "covey:create_task", req.ApprovalID); reason != "" {
			return fail(reason)
		}
		r, err := o.Backlog.SetRoutine(ctx, backlog.Routine{
			OrgID: agent.OrgID, AgentID: agent.ID, ConversationID: task.ConversationID,
			Title: req.Title, Body: req.Body, Rhythm: req.Every,
			Zone: o.Backlog.ZoneOf(ctx, task.ConversationID), CreatedBy: "agent:" + agent.Slug, RequestedBy: task.RequestedBy,
		}, time.Now())
		if err != nil {
			return fail(err.Error())
		}
		return ok(r)
	}
	list, err := o.Backlog.RoutinesOf(ctx, agent.ID, task.ConversationID)
	if err != nil {
		return fail("what repeats cannot be read")
	}
	switch req.Action {
	case "list":
		return ok(list...)
	case "stop":
		titles := make([]string, 0, len(list))
		for _, r := range list {
			if strings.EqualFold(r.Title, strings.TrimSpace(req.Title)) {
				if err := o.Backlog.EndRoutine(ctx, agent.ID, r.ID); err != nil {
					return fail(err.Error())
				}
				return ok()
			}
			titles = append(titles, r.Title)
		}
		if len(titles) == 0 {
			return fail("nothing repeats here")
		}
		return fail("no such title — what repeats here: " + strings.Join(titles, "; "))
	}
	return fail("unknown action " + req.Action)
}

// fireRoutines makes the tasks of the routines whose time has come. As with
// heartbeats, the next time is set first and the task created after the
// commit: a failure costs one run, never a second one.
func (o *Orchestrator) fireRoutines(ctx context.Context) {
	due, err := o.Backlog.ClaimDueRoutines(ctx)
	if err != nil {
		o.Log.Warn("routines", "err", err)
		return
	}
	for _, r := range due {
		agent, err := o.Registry.Get(ctx, r.AgentID)
		if err == nil {
			_, err = o.Backlog.RunRoutine(ctx, r, agent.Slug)
		}
		switch {
		case errors.Is(err, backlog.ErrRoutinePending):
			o.Log.Info("routine skipped: the last run is still open", "agent", r.AgentID, "routine", r.ID)
		case err != nil:
			o.Log.Warn("create routine task", "agent", r.AgentID, "routine", r.ID, "err", err)
		}
	}
}
