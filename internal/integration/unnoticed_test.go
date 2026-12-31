package integration

import (
	"context"
	"log/slog"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
	"covey/internal/config"
	"covey/internal/doctor"
	"covey/internal/notify"
	"covey/internal/runner"
	"covey/internal/workrecord"
)

func (s *stack) noticeTitles(t *testing.T, kind string) []string {
	t.Helper()
	rows, err := s.pool.Query(context.Background(), `SELECT DISTINCT title FROM notifications WHERE kind=$1 ORDER BY 1`, kind)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	out := []string{}
	for rows.Next() {
		var title string
		if err := rows.Scan(&title); err != nil {
			t.Fatal(err)
		}
		out = append(out, title)
	}
	return out
}

// A heartbeat that fails again and again is one message per series (#1050).
func TestAHeartbeatThatKeepsFailingIsReportedOnce(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent, err := s.registry.Create(ctx, s.orgID, "fails-nightly", "Fails nightly", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.registry.SetKilled(ctx, agent.ID, true); err != nil {
		t.Fatal(err)
	}
	run := func(state string) {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Nightly", "Look.", "heartbeat", 3)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state=$2, error='proxy: host 10.0.0.1 refused' WHERE id=$1`, task.ID, state); err != nil {
			t.Fatal(err)
		}
		if task, err = s.backlog.Get(ctx, task.ID); err != nil {
			t.Fatal(err)
		}
		s.orch.NotifyTaskEnded(ctx, task)
	}
	expect := func(n int) {
		t.Helper()
		if got := s.noticeTitles(t, notify.KindHeartbeatFailing); len(got) != n {
			t.Fatalf("%d messages, want %d: %v", len(got), n, got)
		}
	}
	run(backlog.StateFailed)
	run(backlog.StateFailed)
	expect(0)
	run(backlog.StateFailed)
	expect(1)
	run(backlog.StateFailed)
	expect(1)
	if got := s.noticeTitles(t, notify.KindHeartbeatFailing)[0]; !strings.Contains(got, "3 times in a row (proxy: host") {
		t.Errorf("the message names neither series nor cause: %q", got)
	}

	// A success ends the series, the next one is news again.
	run(backlog.StateDone)
	run(backlog.StateFailed)
	run(backlog.StateFailed)
	expect(1)
	run(backlog.StateFailed)
	if _, err := s.pool.Exec(ctx, `UPDATE notifications SET title=title||id WHERE kind=$1`, notify.KindHeartbeatFailing); err != nil {
		t.Fatal(err)
	}
	expect(2)

	if _, err := s.pool.Exec(ctx, `INSERT INTO agent_heartbeats (agent_id, name, task_body, every_seconds, source, last_fired_at)
		VALUES ($1,'Nightly','Look.',3600,'config',now())`, agent.ID); err != nil {
		t.Fatal(err)
	}
	status, err := s.registry.Heartbeats(ctx, agent.ID)
	if err != nil {
		t.Fatal(err)
	}
	for _, hb := range status {
		if hb.Name == "Nightly" && hb.FailedInARow != 3 {
			t.Errorf("the view counts %d failures, want 3", hb.FailedInARow)
		}
	}
}

// A question that waits for days is announced once more, to the people it was
// put to, and no longer once it is answered (#1051).
func TestAWaitingQuestionIsAnnouncedOnceMore(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	sender := s.sender(t, startFakeSMTP(t))
	agent, err := s.registry.Create(ctx, s.orgID, "asks", "Asks", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Which branch", "[mock:block which one?]", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	ask := func(days int) {
		t.Helper()
		if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state='blocked', correlation_key='' WHERE id=$1`, task.ID); err != nil {
			t.Fatal(err)
		}
		if _, err := s.pool.Exec(ctx, `INSERT INTO task_transitions (task_id, from_state, to_state, note, created_at)
			VALUES ($1,'in_progress','blocked','blocked: main or develop?', now()-make_interval(days => $2))`, task.ID, days); err != nil {
			t.Fatal(err)
		}
	}
	waitFor(t, "the first run", 20*time.Second, func() bool {
		st := s.taskState(task.ID)
		return st != backlog.StateOpen && st != backlog.StateInProgress
	})
	remind := func(want int) {
		t.Helper()
		if err := s.orch.RemindOfQuestions(ctx); err != nil {
			t.Fatal(err)
		}
		if got := s.noticeTitles(t, notify.KindQuestionWaiting); len(got) != want {
			t.Fatalf("%d reminders, want %d: %v", len(got), want, got)
		}
	}
	ask(1)
	remind(0)
	ask(5)
	remind(1)
	remind(1)
	if got := s.noticeTitles(t, notify.KindQuestionWaiting)[0]; !strings.Contains(got, "5 days: Which branch") {
		t.Errorf("unclear reminder: %q", got)
	}
	// Answered before the mail went out: nothing to read any more.
	if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state='done' WHERE id=$1`, task.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE notifications SET due_at=now()-interval '1 minute'`); err != nil {
		t.Fatal(err)
	}
	if sent, err := sender.Once(ctx); err != nil || sent != 0 {
		t.Errorf("sent=%d err=%v for an answered question", sent, err)
	}
}

// A disk that runs short is told once per level, the installation's to its
// operators and a runner's to its organisation (#1052).
func TestAFullDiskIsAnnouncedBeforeItIsFull(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	if _, err := s.pool.Exec(ctx, `UPDATE accounts SET platform_role='system_admin' WHERE email='admin@test.local'`); err != nil {
		t.Fatal(err)
	}
	const gb = int64(1) << 30
	free := 100 * gb
	hosts := []runner.HostDisk{}
	w := &doctor.DiskWatch{Pool: s.pool, Notify: s.emitter(), Config: config.Config{DataDir: filepath.Join(t.TempDir(), "none")},
		Runners: func() []runner.HostDisk { return hosts },
		Own:     func() (int64, int64) { return 250 * gb, free }, Log: slog.Default()}
	expect := func(low, critical int) {
		t.Helper()
		for range 2 { // the second look finds nothing new
			if err := w.Once(ctx); err != nil {
				t.Fatal(err)
			}
		}
		if a, b := len(s.noticeTitles(t, notify.KindDiskLow)), len(s.noticeTitles(t, notify.KindDiskCritical)); a != low || b != critical {
			t.Fatalf("low %d, critical %d; want %d and %d", a, b, low, critical)
		}
	}
	expect(0, 0)
	free = 20 * gb
	expect(1, 0)
	free = 5 * gb
	expect(1, 1)
	free = 20 * gb // a little better is no news
	expect(1, 1)
	hosts = append(hosts, runner.HostDisk{RunnerID: uuid.New(), OrgID: s.orgID, TotalBytes: 100 * gb, FreeBytes: 8 * gb})
	expect(2, 1)
}

// The record of one agent does not load the others (#1042).
func TestTheWorkRecordChecksItsOwnAgentAlone(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	var ids []uuid.UUID
	for i := range 3 {
		agent, err := s.registry.Create(ctx, s.orgID, "record-"+strconv.Itoa(i), "Record", "mock", &s.adminID)
		if err != nil {
			t.Fatal(err)
		}
		ids = append(ids, agent.ID)
	}
	asked := map[uuid.UUID]int{}
	b := &workrecord.Builder{Pool: s.pool, Registry: s.registry, Obs: s.obs,
		Skills: func(_ context.Context, _, agentID uuid.UUID) (map[string]string, error) {
			asked[agentID]++
			return nil, nil
		}}
	if _, err := b.Build(ctx, ids[1], time.Now().Add(-24*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if len(asked) != 1 || asked[ids[1]] != 1 {
		t.Errorf("checked %v, want %s alone", asked, ids[1])
	}
}

// A lead that commissions one piece after another starts the count of its
// people anew each time; passing back and forth is refused as before (#1058).
func TestAnOrderFromAboveIsANewPieceOfWork(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	lead, author, reviewer := s.newSupportAgent("series-lead"), s.newSupportAgent("series-author"), s.newSupportAgent("series-reviewer")
	if err := s.registry.SetSupervisor(ctx, author.ID, &lead.ID); err != nil {
		t.Fatal(err)
	}
	root, err := s.backlog.Create(ctx, s.orgID, lead.ID, "Series", idleRun, "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	var links []relayLink
	piece := func(i int) {
		n := " " + strconv.Itoa(i)
		links = append(links,
			relayLink{from: "series-lead", agentID: author.ID, title: "Order" + n},
			relayLink{from: "series-author", agentID: reviewer.ID, title: "Check" + n},
			relayLink{from: "series-reviewer", agentID: author.ID, title: "Correct" + n},
			relayLink{from: "series-author", agentID: reviewer.ID, title: "Check again" + n},
			relayLink{from: "series-reviewer", agentID: lead.ID, title: "Accept" + n})
	}
	for i := range 6 {
		piece(i)
	}
	last := relayChain(t, s, root.ID, links)
	h, err := s.backlog.HandOversOf(ctx, last.ID, "series-author")
	if err != nil {
		t.Fatal(err)
	}
	if h.Rounds != 2 || h.Length != 5 {
		t.Errorf("author: %+v, want 2 rounds in a piece of 5", h)
	}
	if h, err = s.backlog.HandOversOf(ctx, last.ID, "series-lead"); err != nil || h.Orders != 6 || h.Rounds != 0 {
		t.Errorf("lead: %+v (%v), want 6 orders and no round", h, err)
	}

	// Straight back to the one it came from is a round, not an order.
	pingpong := relayChain(t, s, root.ID, []relayLink{
		{from: "series-lead", agentID: author.ID, title: "Do it"},
		{from: "series-author", agentID: lead.ID, title: "Is it right?"},
		{from: "series-lead", agentID: author.ID, title: "No"},
		{from: "series-author", agentID: lead.ID, title: "Now?"},
	})
	if h, err = s.backlog.HandOversOf(ctx, pingpong.ID, "series-author"); err != nil || h.Rounds != 2 || h.Length != 4 {
		t.Errorf("back and forth: %+v (%v), want 2 rounds in a piece of 4", h, err)
	}
}

// The notice about a refused hand-over ends once the work moved on (#1058).
func TestARefusedHandOverIsNoNewsOnceTheWorkMoved(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	sender := s.sender(t, startFakeSMTP(t))
	from, to := s.newSupportAgent("refused-from"), s.newSupportAgent("refused-to")
	stopped, err := s.backlog.Create(ctx, s.orgID, from.ID, "Stopped here", idleRun, "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	refuse := func() {
		t.Helper()
		if err := s.emitter().Emit(ctx, notify.Event{OrgID: s.orgID, AgentID: from.ID, About: to.ID,
			Class: notify.ClassDecision, Kind: notify.KindDelegationRefused, SubjectID: &stopped.ID, Title: "refused", Hold: time.Hour}); err != nil {
			t.Fatal(err)
		}
		if sent, err := sender.Once(ctx); err != nil || sent != 0 {
			t.Fatalf("sent=%d err=%v before the hour was over", sent, err)
		}
		if _, err := s.pool.Exec(ctx, `UPDATE notifications SET due_at=now()-interval '1 minute' WHERE state='pending'`); err != nil {
			t.Fatal(err)
		}
	}
	refuse()
	if sent, err := sender.Once(ctx); err != nil || sent != 1 {
		t.Fatalf("sent=%d err=%v, want the message while nothing moved", sent, err)
	}
	refuse()
	if _, err := s.backlog.CreateChild(ctx, stopped.ID, backlog.ChildSpec{AgentID: to.ID, Title: "Another way", Body: idleRun, Origin: "agent:refused-from"}); err != nil {
		t.Fatal(err)
	}
	if sent, err := sender.Once(ctx); err != nil || sent != 0 {
		t.Errorf("sent=%d err=%v although the work moved on", sent, err)
	}
}
