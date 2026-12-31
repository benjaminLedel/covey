package integration

import (
	"net/http"
	"net/http/httptest"
	"sync/atomic"

	"context"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/agents"
	"covey/internal/memory"
)

// Heartbeats that would only find out that there is nothing to do (#1044): the
// list in the wiki is empty, the access is missing, the wiki did not change.

func (s *stack) makeDue(t *testing.T, agentID uuid.UUID) {
	t.Helper()
	if _, err := s.pool.Exec(context.Background(),
		"UPDATE agent_heartbeats SET last_fired_at=now()-interval '30 hours' WHERE agent_id=$1", agentID); err != nil {
		t.Fatal(err)
	}
}

// tick makes the agent's heartbeats due and waits until the tick took them.
func (s *stack) tick(t *testing.T, agentID uuid.UUID) {
	t.Helper()
	s.makeDue(t, agentID)
	waitFor(t, "the tick", 15*time.Second, func() bool {
		var waiting int
		_ = s.pool.QueryRow(context.Background(), `SELECT count(*) FROM agent_heartbeats
			WHERE agent_id=$1 AND last_fired_at < now()-interval '1 hour'`, agentID).Scan(&waiting)
		return waiting == 0
	})
	time.Sleep(time.Second) // the gate is asked after the schedule moved on
}

func (s *stack) doneRuns(t *testing.T, agentID uuid.UUID, title string) (done, total int) {
	t.Helper()
	if err := s.pool.QueryRow(context.Background(), `SELECT count(*) FILTER (WHERE state='done'), count(*)
		FROM backlog_tasks WHERE agent_id=$1 AND title=$2`, agentID, title).Scan(&done, &total); err != nil {
		t.Fatal(err)
	}
	return done, total
}

func TestHeartbeatGatedOnAWikiList(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent, err := s.registry.Create(ctx, s.orgID, "waiting-list", "Waiting List", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":      "# Waiting",
		"HEARTBEAT.md": "- alle: 1h nur-wenn: wiki:waiting-for-customer titel: Answers aufgabe: Look. [mock:result looked]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	write := func(body string) {
		t.Helper()
		if _, err := s.mem.Write(ctx, agent.ID, memory.PageInput{Slug: "waiting-for-customer",
			Title: "Waiting for customer", Type: "thema", Body: body}); err != nil {
			t.Fatal(err)
		}
	}
	s.tick(t, agent.ID)
	write("# Waiting for the customer\n\nNothing at the moment.")
	s.tick(t, agent.ID)
	if _, n := s.doneRuns(t, agent.ID, "Answers"); n != 0 {
		t.Fatalf("no page and an empty list wake nobody, got %d runs", n)
	}
	write("# Waiting for the customer\n\n- #12 asked on Monday")
	for want := 1; want <= 2; want++ { // what it waits for changes elsewhere: every interval fires
		s.tick(t, agent.ID)
		waitFor(t, "a run for the listed entry", 20*time.Second, func() bool {
			done, _ := s.doneRuns(t, agent.ID, "Answers")
			return done == want
		})
	}
}

func TestHeartbeatPausesWithoutAccess(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent, err := s.registry.Create(ctx, s.orgID, "no-token", "No Token", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":   "# No token",
		"ACCESS.md": "- system: jira scope: read",
		"HEARTBEAT.md": "- alle: 1h nur-wenn: jira:assigned titel: Inbox aufgabe: Look. [mock:result looked]\n" +
			"- alle: 2h nur-wenn: jira:assigned titel: Second aufgabe: Look. [mock:result looked]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	reason := func(name string) string {
		t.Helper()
		hbs, err := s.registry.Heartbeats(ctx, agent.ID)
		if err != nil {
			t.Fatal(err)
		}
		for _, hb := range hbs {
			if hb.Name == name {
				return hb.NoAccess
			}
		}
		t.Fatalf("no heartbeat %q", name)
		return ""
	}
	told := func() (n int) {
		t.Helper()
		if err := s.pool.QueryRow(ctx, "SELECT count(DISTINCT title) FROM notifications WHERE title LIKE 'No Token has no access%'").Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}

	// Switched off for the organisation.
	s.tick(t, agent.ID)
	s.tick(t, agent.ID)
	if r := reason("Inbox"); r == "" || reason("Second") != r {
		t.Fatalf("both are paused for the same reason, got %q and %q", r, reason("Second"))
	}
	if n := told(); n != 1 {
		t.Fatalf("one missing access, told %d times", n)
	}
	// Switched on, but no token: another reason, said once as well.
	if _, err := s.pool.Exec(ctx, `INSERT INTO target_plugins (org_id, name, kind, enabled) VALUES ($1,'jira','builtin',TRUE)
		ON CONFLICT (org_id, name) DO UPDATE SET enabled=TRUE`, s.orgID); err != nil {
		t.Fatal(err)
	}
	s.tick(t, agent.ID)
	s.tick(t, agent.ID)
	if n := told(); n != 2 {
		t.Fatalf("a second reason is told once more, got %d", n)
	}
	if _, n := s.doneRuns(t, agent.ID, "Inbox"); n != 0 {
		t.Fatalf("a run could only report the missing access, got %d", n)
	}

	// The access is there: it runs again by itself. The address leads nowhere,
	// and a check that fails for that is no missing access.
	for key, value := range map[string]string{"jira_token": "test", "jira_url": "http://127.0.0.1:1"} {
		if err := s.secrets.PutAgent(ctx, s.orgID, agent.ID, key, value); err != nil {
			t.Fatal(err)
		}
	}
	s.tick(t, agent.ID)
	waitFor(t, "the resumed heartbeat", 20*time.Second, func() bool {
		done, _ := s.doneRuns(t, agent.ID, "Inbox")
		return done == 1
	})
	if r := reason("Inbox"); r != "" {
		t.Fatalf("still paused: %q", r)
	}
}

func TestWikiCleanupOnlyWhenTheWikiChanged(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	s.registry.SystemHeartbeats = []agents.Heartbeat{{Name: agents.WikiCleanupName, Every: 24 * time.Hour,
		Task: "Tidy up. [mock:result tidy]"}}
	agent, err := s.registry.Create(ctx, s.orgID, "tidy", "Tidy", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Tidy"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	write := func(slug string) {
		t.Helper()
		if _, err := s.mem.Write(ctx, agent.ID, memory.PageInput{Slug: slug, Title: slug, Type: "thema", Body: "text of " + slug}); err != nil {
			t.Fatal(err)
		}
	}
	runs := func(want int) {
		t.Helper()
		waitFor(t, "the cleanup", 20*time.Second, func() bool {
			done, _ := s.doneRuns(t, agent.ID, agents.WikiCleanupName)
			return done == want
		})
	}
	s.tick(t, agent.ID)
	if _, n := s.doneRuns(t, agent.ID, agents.WikiCleanupName); n != 0 {
		t.Fatalf("an empty wiki needs no cleanup, got %d", n)
	}
	write("acme")
	s.tick(t, agent.ID)
	runs(1)
	// A day later: everything so far is old.
	if _, err := s.pool.Exec(ctx, `UPDATE task_transitions SET created_at=created_at-interval '1 day'
		WHERE task_id IN (SELECT id FROM backlog_tasks WHERE agent_id=$1)`, agent.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, "UPDATE wiki_log SET created_at=created_at-interval '1 day' WHERE agent_id=$1", agent.ID); err != nil {
		t.Fatal(err)
	}
	s.tick(t, agent.ID)
	if _, n := s.doneRuns(t, agent.ID, agents.WikiCleanupName); n != 1 {
		t.Fatalf("an unchanged wiki is not tidied again, got %d runs", n)
	}
	write("globex")
	s.tick(t, agent.ID)
	runs(2)
}

// While the check fails, the first run fires and the next ones keep their
// distance; a person is told once, and an answer ends it (#1046).
func TestHeartbeatKeepsItsDistanceDuringAnOutage(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	var up atomic.Bool
	jira := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		if !up.Load() {
			http.Error(w, "<html>bad gateway</html>", http.StatusBadGateway)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"issues":[],"total":0,"isLast":true}`))
	}))
	defer jira.Close()
	if _, err := s.pool.Exec(ctx, `INSERT INTO target_plugins (org_id, name, kind, enabled) VALUES ($1,'jira','builtin',TRUE)
		ON CONFLICT (org_id, name) DO UPDATE SET enabled=TRUE`, s.orgID); err != nil {
		t.Fatal(err)
	}
	var ids []uuid.UUID
	for _, slug := range []string{"outage-one", "outage-two"} {
		agent, err := s.registry.Create(ctx, s.orgID, slug, slug, "mock", &s.adminID)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Outage", "ACCESS.md": "- system: jira scope: read",
			"HEARTBEAT.md": "- alle: 5m nur-wenn: jira:assigned titel: Inbox aufgabe: Look. [mock:result looked]"}, &s.adminID); err != nil {
			t.Fatal(err)
		}
		for key, value := range map[string]string{"jira_token": "test", "jira_url": jira.URL} {
			if err := s.secrets.PutAgent(ctx, s.orgID, agent.ID, key, value); err != nil {
				t.Fatal(err)
			}
		}
		ids = append(ids, agent.ID)
	}
	one := ids[0]
	runs := func(want int) {
		t.Helper()
		waitFor(t, "the run", 20*time.Second, func() bool {
			done, n := s.doneRuns(t, one, "Inbox")
			return done == want && n == want
		})
	}
	s.tick(t, one)
	runs(1)
	s.tick(t, one)
	s.tick(t, one)
	runs(1)

	// It has lasted: a person hears of it once, not once per agent.
	for _, id := range ids {
		if _, err := s.pool.Exec(ctx, `UPDATE agent_heartbeats SET check_failing_since=now()-interval '3 hours',
			woken_at=now()-interval '2 hours' WHERE agent_id=$1`, id); err != nil {
			t.Fatal(err)
		}
		s.tick(t, id)
		s.tick(t, id)
	}
	runs(2)
	var told int
	if err := s.pool.QueryRow(ctx, "SELECT count(DISTINCT title) FROM notifications WHERE title LIKE '%has not answered for an hour%'").Scan(&told); err != nil {
		t.Fatal(err)
	}
	if told != 1 {
		t.Fatalf("one system is down, told %d times", told)
	}

	up.Store(true)
	s.tick(t, one)
	hbs, err := s.registry.Heartbeats(ctx, one)
	if err != nil {
		t.Fatal(err)
	}
	if hbs[0].FailingSince != nil {
		t.Fatalf("the check was answered, still failing since %s", hbs[0].FailingSince)
	}
}
