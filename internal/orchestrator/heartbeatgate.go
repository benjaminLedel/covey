package orchestrator

import (
	"context"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"covey/internal/agents"
	"covey/internal/notify"
	"covey/internal/secrets"
	"covey/internal/target/store"
)

// gate is the answer to a heartbeat's nur-wenn: condition.
type gate struct {
	work bool
	sig  string // signature of the backlog; empty where the plugin supplies none
	// noAccess says why the condition cannot be asked at all: the system is
	// switched off, or the agent has no credential for it. Neither passes by
	// itself, unlike a connection error, and a run woken for it can only
	// report the same thing again (#1044). Empty = it could be asked.
	noAccess string
	// failed is why the check got no answer; work is true then (#1046).
	failed error
}

// While the check of a heartbeat fails, the first run still fires: a single
// hiccup loses nothing. The next one comes after outageFirstGap, then the
// distance doubles up to outageMaxGap, which leaves a daily heartbeat alone. A
// run cannot do more about the outage than the check can, and the check keeps
// its interval.
const (
	outageFirstGap = time.Hour
	outageMaxGap   = 12 * time.Hour
	// The wake is noted a moment after the tick, so an hourly heartbeat would
	// miss its hour by seconds.
	outageSlack = 5 * time.Minute
	// outageTellAgain: one message per organisation and system for this long,
	// however many agents are gated on it.
	outageTellAgain = 24 * time.Hour
)

// outageDue reports whether a heartbeat fires although its check has been
// failing since the given time.
func outageDue(since, woken *time.Time, now time.Time) bool {
	if since == nil || woken == nil || woken.Before(*since) {
		return true
	}
	gap := min(max(woken.Sub(*since), outageFirstGap), outageMaxGap)
	return now.Sub(*woken) >= gap-outageSlack
}

// firesDuringOutage notes a failed check, tells a person once it has lasted,
// and answers whether the heartbeat fires this time.
func (o *Orchestrator) firesDuringOutage(ctx context.Context, orgID, agentID uuid.UUID, name, onlyIf string,
	since, woken *time.Time, cause error) bool {
	if since == nil {
		if _, err := o.Pool.Exec(ctx,
			"UPDATE agent_heartbeats SET check_failing_since=now() WHERE agent_id=$1 AND name=$2", agentID, name); err != nil {
			o.Log.Warn("heartbeat outage not noted", "agent", agentID, "name", name, "err", err)
		}
		return true
	}
	if time.Since(*since) >= outageFirstGap {
		o.tellOutage(ctx, orgID, agentID, name, onlyIf, cause)
	}
	return outageDue(since, woken, time.Now())
}

func (o *Orchestrator) tellOutage(ctx context.Context, orgID, agentID uuid.UUID, name, onlyIf string, cause error) {
	system, _, _ := strings.Cut(onlyIf, ":")
	tag, err := o.Pool.Exec(ctx, `UPDATE agent_heartbeats SET check_failing_told_at=now()
		WHERE agent_id=$1 AND name=$2 AND NOT EXISTS (
			SELECT 1 FROM agent_heartbeats h JOIN agents a ON a.id=h.agent_id
			WHERE a.org_id=$3 AND split_part(h.only_if, ':', 1)=$4
			  AND h.check_failing_told_at > now() - make_interval(secs => $5))`,
		agentID, name, orgID, system, outageTellAgain.Seconds())
	if err != nil {
		o.Log.Warn("heartbeat outage: message not noted", "agent", agentID, "name", name, "err", err)
		return
	}
	if tag.RowsAffected() == 0 {
		return
	}
	o.emit(ctx, notify.Event{OrgID: orgID, AgentID: agentID, Class: notify.ClassOps, Kind: notify.KindSystemDown,
		Title: fmt.Sprintf("%s has not answered for an hour (%s) — heartbeats that wait for it run less often until it does",
			o.systemLabel(ctx, orgID, system), outageCause(cause)),
		Link: "/agents/" + agentID.String()})
}

// outageCause shortens an error to what fits a title: a gateway answers with a
// whole HTML page.
func outageCause(err error) string {
	text, _, _ := strings.Cut(err.Error(), "<")
	text = strings.Trim(strings.Join(strings.Fields(text), " "), " :")
	if r := []rune(text); len(r) > 160 {
		text = string(r[:160]) + "…"
	}
	return text
}

// endOutage: the check got an answer. When a person was told stays, so a
// system that comes and goes is not a message each time.
func (o *Orchestrator) endOutage(ctx context.Context, agentID uuid.UUID, name string) {
	if _, err := o.Pool.Exec(ctx,
		"UPDATE agent_heartbeats SET check_failing_since=NULL WHERE agent_id=$1 AND name=$2", agentID, name); err != nil {
		o.Log.Warn("heartbeat outage not ended", "agent", agentID, "name", name, "err", err)
	}
}

// missingAccess tells the errors that say "there is none" from those that say
// "I could not look". Only the former pause a heartbeat.
func missingAccess(err error) bool {
	return errors.Is(err, secrets.ErrNotFound) || errors.Is(err, store.ErrNotFound)
}

func noSecret(key string) string {
	return "the secret " + key + " is not stored or not assigned to the agent"
}

// listEntry is a line of a Markdown page that lists something: a bullet, a
// numbered item, a task that is not ticked off, a table row.
var (
	listEntry  = regexp.MustCompile(`^\s*(?:[-*+]|\d+[.)])\s+(.*\S)`)
	tickedOff  = regexp.MustCompile(`^\[[xX]\]`)
	tableRule  = regexp.MustCompile(`^\s*\|?\s*:?-{3,}`)
	tableEntry = regexp.MustCompile(`^\s*\|.*[^\s|:-].*\|`)
)

// listsSomething reports whether a wiki page kept as a list has an open entry.
// Headings and prose around the list do not count: a waiting list says what it
// is for also while nothing waits.
func listsSomething(body string) bool {
	header := true // a table's first row names its columns
	for _, line := range strings.Split(body, "\n") {
		if m := listEntry.FindStringSubmatch(line); m != nil {
			if !tickedOff.MatchString(m[1]) {
				return true
			}
			continue
		}
		switch {
		case tableRule.MatchString(line):
			header = false
		case tableEntry.MatchString(line):
			if !header {
				return true
			}
		default:
			header = true
		}
	}
	return false
}

// wikiGate answers nur-wenn: wiki:<page>. It has no signature on purpose: what
// the agent waits for happens elsewhere, so an unchanged list is no reason to
// skip.
func (o *Orchestrator) wikiGate(ctx context.Context, agentID uuid.UUID, page string) gate {
	if o.Memory == nil {
		return gate{work: true}
	}
	entry, err := o.Memory.Read(ctx, agentID, page)
	if errors.Is(err, pgx.ErrNoRows) {
		return gate{}
	}
	if err != nil {
		o.Log.Warn("nur-wenn: wiki page not readable — firing anyway", "agent", agentID, "page", page, "err", err)
		return gate{work: true}
	}
	return gate{work: listsSomething(entry.Content)}
}

// pauseHeartbeat notes that a heartbeat cannot be gated for lack of access and
// tells a person, once per agent and reason: two heartbeats on one system are
// one missing token.
func (o *Orchestrator) pauseHeartbeat(ctx context.Context, orgID, agentID uuid.UUID, name, reason string) {
	var told bool
	if err := o.Pool.QueryRow(ctx,
		"SELECT EXISTS (SELECT 1 FROM agent_heartbeats WHERE agent_id=$1 AND no_access=$2)",
		agentID, reason).Scan(&told); err != nil {
		o.Log.Warn("heartbeat pause not readable", "agent", agentID, "name", name, "err", err)
		return
	}
	if _, err := o.Pool.Exec(ctx,
		"UPDATE agent_heartbeats SET no_access=$3 WHERE agent_id=$1 AND name=$2", agentID, name, reason); err != nil {
		// Not noted means not told either: the next tick tries both again.
		o.Log.Warn("heartbeat pause not noted", "agent", agentID, "name", name, "err", err)
		return
	}
	if told {
		return
	}
	o.emit(ctx, notify.Event{OrgID: orgID, AgentID: agentID, Class: notify.ClassOps, Kind: notify.KindCredential,
		Title: fmt.Sprintf("%s has no access: %s — %q is paused until it does", o.agentName(ctx, agentID), reason, name),
		Link:  "/agents/" + agentID.String()})
}

// wikiChangedSinceCleanup reports whether the nightly cleanup has anything to
// look at: the agent has pages, and one was written since the last cleanup that
// finished. What a run learned is filed just after its task is done, so the
// cleanup's own insight does not count as a change. Fail-open.
func (o *Orchestrator) wikiChangedSinceCleanup(ctx context.Context, agentID uuid.UUID) bool {
	var changed bool
	err := o.Pool.QueryRow(ctx, `
		SELECT EXISTS (SELECT 1 FROM wiki_pages WHERE agent_id=$1)
		   AND EXISTS (SELECT 1 FROM wiki_log WHERE agent_id=$1 AND created_at > COALESCE((
			SELECT max(tr.created_at) FROM backlog_tasks t JOIN task_transitions tr ON tr.task_id=t.id
			WHERE t.agent_id=$1 AND t.title=$2 AND tr.to_state='done'
			  AND (t.origin='heartbeat' OR t.origin LIKE 'continuation:%')) + interval '5 minutes', '-infinity'))`,
		agentID, agents.WikiCleanupName).Scan(&changed)
	if err != nil {
		o.Log.Warn("wiki cleanup: changes not readable — firing anyway", "agent", agentID, "err", err)
		return true
	}
	return changed
}
