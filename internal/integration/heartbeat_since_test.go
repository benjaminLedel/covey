package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/benjaminLedel/covey-plugin-sdk/target"
)

// sinceSigTestSystem is a queue of threads that signs item by item and can
// tell its own notes from everyone else's (HasWorkSignedSince, the way the
// GitLab plugin reads note authors). Its "work" action answers thread t1 —
// and while the run is going on, a person writes on t1 (the thread the agent
// answered) and on t2 (one it did not touch).
type sinceSigTestSystem struct{}

type sinceNote struct {
	id     int
	author string
}

var sinceSigState struct {
	sync.Mutex
	nextID  int
	threads map[string][]sinceNote
}

func init() {
	target.Register(target.Descriptor{
		Name: "sincesigtest", Kind: "builtin", NoCredentials: true,
		System: sinceSigTestSystem{},
	})
}

func (sinceSigTestSystem) Name() string { return "sincesigtest" }
func (sinceSigTestSystem) ActionSubject(action string, _ json.RawMessage) string {
	return "sincesigtest:" + action
}
func (sinceSigTestSystem) PromptDoc() string { return "" }
func (sinceSigTestSystem) HasWork(context.Context, target.Credential) (bool, error) {
	return true, nil
}
func (sinceSigTestSystem) SignsWorkItems() bool { return true }
func (sinceSigTestSystem) WritesWorkSignature(subject string) bool {
	return subject == "sincesigtest:work"
}

func sinceEntries() []target.WorkEntry {
	var entries []target.WorkEntry
	for key, notes := range sinceSigState.threads {
		last := 0
		for _, n := range notes {
			if n.id > last {
				last = n.id
			}
		}
		entries = append(entries, target.WorkEntry{Key: key, Version: fmt.Sprint(last)})
	}
	return entries
}

func (sinceSigTestSystem) HasWorkSigned(context.Context, target.Credential, string) (bool, string, error) {
	sinceSigState.Lock()
	defer sinceSigState.Unlock()
	entries := sinceEntries()
	return len(entries) > 0, target.WorkSignature(entries), nil
}

func (sinceSigTestSystem) HasWorkSignedSince(_ context.Context, _ target.Credential, _, fired string) (bool, string, error) {
	sinceSigState.Lock()
	defer sinceSigState.Unlock()
	firedEntries, _ := target.WorkEntries(fired)
	firedAt := map[string]string{}
	for _, e := range firedEntries {
		firedAt[e.Key] = e.Version
	}
	entries := sinceEntries()
	for i, e := range entries {
		was, ok := firedAt[e.Key]
		if !ok {
			continue
		}
		var wasID int
		fmt.Sscan(was, &wasID)
		for _, n := range sinceSigState.threads[e.Key] {
			if n.id > wasID && n.author != "agent" {
				entries[i].Version = was
				break
			}
		}
	}
	return len(entries) > 0, target.WorkSignature(entries), nil
}

func (sinceSigTestSystem) Execute(_ context.Context, action string, _ json.RawMessage, _ target.Credential) (any, error) {
	if action != "work" {
		return nil, nil
	}
	sinceSigState.Lock()
	defer sinceSigState.Unlock()
	add := func(key, author string) {
		sinceSigState.nextID++
		sinceSigState.threads[key] = append(sinceSigState.threads[key], sinceNote{sinceSigState.nextID, author})
	}
	add("t1", "agent")
	add("t1", "ada")
	add("t2", "ada")
	return map[string]int{"answered": 1}, nil
}

// TestHeartbeatRunKeepsForeignNotesDuringTheRun: a person's note that lands
// while the run is going on — on the thread the agent answered and on one it
// did not touch — must not be marked as handled. The watermark stays behind
// for both, and the next tick fires again.
func TestHeartbeatRunKeepsForeignNotesDuringTheRun(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	sinceSigState.Lock()
	sinceSigState.nextID = 2
	sinceSigState.threads = map[string][]sinceNote{
		"t1": {{1, "ada"}},
		"t2": {{2, "ada"}},
	}
	sinceSigState.Unlock()

	agent, err := s.registry.Create(ctx, s.orgID, "puls-faden", "Puls Faden", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":   "# Puls Faden",
		"ACCESS.md": "- system: sincesigtest scope: write,read",
		"HEARTBEAT.md": "- alle: 1h nur-wenn: sincesigtest titel: Faeden " +
			"aufgabe: Antworte. [mock:action sincesigtest/work {}] [mock:result beantwortet]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `INSERT INTO target_plugins (org_id, name, kind, enabled)
		VALUES ($1,'sincesigtest','builtin',TRUE) ON CONFLICT DO NOTHING`, s.orgID); err != nil {
		t.Fatal(err)
	}

	due := func() {
		t.Helper()
		if _, err := s.pool.Exec(ctx,
			"UPDATE agent_heartbeats SET last_fired_at = now() - interval '2 hours' WHERE agent_id=$1 AND name='Faeden'",
			agent.ID); err != nil {
			t.Fatal(err)
		}
	}
	runs := func() (done, total int) {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Title == "Faeden" {
				total++
				if task.State == "done" {
					done++
				}
			}
		}
		return done, total
	}
	watermark := func() string {
		var w string
		if err := s.pool.QueryRow(ctx,
			"SELECT last_work_sig FROM agent_heartbeats WHERE agent_id=$1 AND name='Faeden'", agent.ID).Scan(&w); err != nil {
			t.Fatal(err)
		}
		return w
	}

	due()
	waitFor(t, "first run done", 20*time.Second, func() bool { d, _ := runs(); return d == 1 })
	// Fired on "t1@1,t2@2". The run's own note on t1 is followed by ada's, and
	// t2 got a note from ada alone: neither may count as handled.
	waitFor(t, "watermark refreshed", 5*time.Second, func() bool { return watermark() != "t1@1,t2@2" })
	if got := watermark(); got != "" {
		t.Fatalf("foreign notes during the run must stay new: watermark %q", got)
	}

	due()
	waitFor(t, "a second run for the notes that arrived during the first", 20*time.Second,
		func() bool { d, _ := runs(); return d == 2 })
}
