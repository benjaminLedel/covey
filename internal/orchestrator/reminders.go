package orchestrator

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
	"covey/internal/notify"
)

// What nobody hears about because each single event is small: a heartbeat that
// fails every time (#1050), a question nobody answers (#1051).

// failuresInARow is when a heartbeat that keeps failing is worth a message. One
// failure is noise, two can be a bad night.
const failuresInARow = 3

// notifyFailingHeartbeat tells once per series that a heartbeat has not
// succeeded any more. The cause named is the last one: a series with changing
// causes is a heartbeat that does not work, all the same.
func (o *Orchestrator) notifyFailingHeartbeat(ctx context.Context, task backlog.Task) {
	if o.Pool == nil || o.Notify == nil {
		return
	}
	var failed int
	var told bool
	err := o.Pool.QueryRow(ctx, `WITH last_good AS (
			SELECT COALESCE(max(created_at), '-infinity') AS at FROM backlog_tasks
			WHERE agent_id=$1 AND origin='heartbeat' AND title=$2 AND state='done'
		)
		SELECT (SELECT count(*) FROM backlog_tasks t, last_good
		         WHERE t.agent_id=$1 AND t.origin='heartbeat' AND t.title=$2 AND t.state='failed' AND t.created_at > at),
		       EXISTS (SELECT 1 FROM notifications n JOIN backlog_tasks t ON t.id=n.subject_id, last_good
		         WHERE n.kind=$3 AND t.agent_id=$1 AND t.title=$2 AND t.created_at > at)`,
		task.AgentID, task.Title, notify.KindHeartbeatFailing).Scan(&failed, &told)
	if err != nil {
		o.Log.Warn("failures of the heartbeat not counted", "agent", task.AgentID, "name", task.Title, "err", err)
		return
	}
	if failed < failuresInARow || told {
		return
	}
	cause := "no reason given"
	if task.Error != nil && *task.Error != "" {
		cause = outageCause(errors.New(*task.Error))
	}
	id := task.ID
	o.emit(ctx, notify.Event{
		OrgID: task.OrgID, AgentID: task.AgentID,
		Class: notify.ClassOps, Kind: notify.KindHeartbeatFailing, SubjectID: &id,
		Title: fmt.Sprintf("%s: the heartbeat %q has failed %d times in a row (%s)",
			o.agentName(ctx, task.AgentID), task.Title, failed, cause),
		Link: "/agents/" + task.AgentID.String(),
	})
}

const (
	// questionPatience is how long a question waits before it is announced once
	// more: long enough for a weekend.
	questionPatience = 3 * 24 * time.Hour
	remindEvery      = time.Hour
)

func (o *Orchestrator) reminderLoop(ctx context.Context) {
	if o.Pool == nil || o.Notify == nil {
		return
	}
	t := time.NewTicker(remindEvery)
	defer t.Stop()
	for {
		if err := o.RemindOfQuestions(ctx); err != nil && ctx.Err() == nil {
			o.Log.Warn("waiting questions not looked at", "err", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

// RemindOfQuestions announces every question once more that has waited for some
// days. The agent does not come back to it by itself, so an overlooked question
// is a task that never ends.
func (o *Orchestrator) RemindOfQuestions(ctx context.Context) error {
	rows, err := o.Pool.Query(ctx, `SELECT t.id, t.org_id, t.agent_id, t.title, t.conversation_id IS NOT NULL,
			extract(day FROM now() - q.created_at)::int
		`+backlog.OpenQuestionsSQL+`
		  AND q.created_at < now() - make_interval(secs => $1)
		  AND NOT EXISTS (SELECT 1 FROM notifications n
		       WHERE n.kind = $2 AND n.subject_id = t.id AND n.created_at > q.created_at)
		ORDER BY q.created_at LIMIT 200`, questionPatience.Seconds(), notify.KindQuestionWaiting)
	if err != nil {
		return err
	}
	type waiting struct {
		id, org, agent uuid.UUID
		title          string
		private        bool
		days           int
	}
	var all []waiting
	for rows.Next() {
		var w waiting
		if err := rows.Scan(&w.id, &w.org, &w.agent, &w.title, &w.private, &w.days); err != nil {
			rows.Close()
			return err
		}
		all = append(all, w)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return err
	}
	for _, w := range all {
		// The title is the message, and the reader need not be in the
		// conversation (see NotifyTaskEnded).
		if w.private {
			w.title = backlog.RedactedTitle
		}
		o.emit(ctx, notify.Event{
			OrgID: w.org, AgentID: w.agent,
			Class: notify.ClassDecision, Kind: notify.KindQuestionWaiting, SubjectID: &w.id,
			Title: fmt.Sprintf("%s has been waiting for an answer for %d days: %s", o.agentName(ctx, w.agent), w.days, w.title),
			Link:  "/inbox",
		})
	}
	return nil
}
