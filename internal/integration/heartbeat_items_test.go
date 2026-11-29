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

// itemSigTestSystem is a queue of cases that signs item by item
// (target.ItemSigner). Its "work" action answers the next two waiting cases,
// which moves their entries — the way a note moves a ticket's version.
type itemSigTestSystem struct{}

var itemSigState struct {
	sync.Mutex
	version map[string]int
}

func init() {
	target.Register(target.Descriptor{
		Name: "itemsigtest", Kind: "builtin", NoCredentials: true,
		System: itemSigTestSystem{},
	})
}

func (itemSigTestSystem) Name() string { return "itemsigtest" }
func (itemSigTestSystem) ActionSubject(action string, _ json.RawMessage) string {
	return "itemsigtest:" + action
}
func (itemSigTestSystem) PromptDoc() string { return "" }
func (itemSigTestSystem) HasWork(context.Context, target.Credential) (bool, error) {
	return true, nil
}
func (itemSigTestSystem) SignsWorkItems() bool { return true }
func (itemSigTestSystem) WritesWorkSignature(subject string) bool {
	return subject == "itemsigtest:work"
}
func (itemSigTestSystem) HasWorkSigned(context.Context, target.Credential, string) (bool, string, error) {
	itemSigState.Lock()
	defer itemSigState.Unlock()
	var entries []target.WorkEntry
	for key, v := range itemSigState.version {
		entries = append(entries, target.WorkEntry{Key: key, Version: fmt.Sprint(v)})
	}
	return len(entries) > 0, target.WorkSignature(entries), nil
}
func (itemSigTestSystem) Execute(_ context.Context, action string, _ json.RawMessage, _ target.Credential) (any, error) {
	if action != "work" {
		return nil, nil
	}
	itemSigState.Lock()
	defer itemSigState.Unlock()
	answered := 0
	for _, key := range []string{"c1", "c2", "c3", "c4"} {
		if itemSigState.version[key] == 1 && answered < 2 {
			itemSigState.version[key] = 2
			answered++
		}
	}
	return map[string]int{"answered": answered}, nil
}

// TestHeartbeatRunLeavingCasesStaysAwake is #764: a run that answers two of
// four waiting cases and ends must not mark the other two as handled. The
// next tick fires for them; once every case is answered, nothing fires.
func TestHeartbeatRunLeavingCasesStaysAwake(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	itemSigState.Lock()
	itemSigState.version = map[string]int{"c1": 1, "c2": 1, "c3": 1, "c4": 1}
	itemSigState.Unlock()

	agent, err := s.registry.Create(ctx, s.orgID, "puls-faelle", "Puls Fälle", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":   "# Puls Fälle",
		"ACCESS.md": "- system: itemsigtest scope: write,read",
		"HEARTBEAT.md": "- alle: 1h nur-wenn: itemsigtest titel: Faelle " +
			"aufgabe: Beantworte zwei. [mock:action itemsigtest/work {}] [mock:result zwei beantwortet]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `INSERT INTO target_plugins (org_id, name, kind, enabled)
		VALUES ($1,'itemsigtest','builtin',TRUE) ON CONFLICT DO NOTHING`, s.orgID); err != nil {
		t.Fatal(err)
	}

	due := func() {
		t.Helper()
		if _, err := s.pool.Exec(ctx,
			"UPDATE agent_heartbeats SET last_fired_at = now() - interval '2 hours' WHERE agent_id=$1 AND name='Faelle'",
			agent.ID); err != nil {
			t.Fatal(err)
		}
	}
	runs := func() (done, total int) {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Title == "Faelle" {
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
			"SELECT last_work_sig FROM agent_heartbeats WHERE agent_id=$1 AND name='Faelle'", agent.ID).Scan(&w); err != nil {
			t.Fatal(err)
		}
		return w
	}

	due()
	waitFor(t, "first run done", 20*time.Second, func() bool { d, _ := runs(); return d == 1 })
	// The task is done before the refresh has written the watermark.
	waitFor(t, "watermark advanced", 5*time.Second, func() bool { return watermark() != "" && watermark() != "c1@1,c2@1,c3@1,c4@1" })
	if got, want := watermark(), "c1@2,c2@2"; got != want {
		t.Fatalf("only the answered cases are handled: got %q, want %q", got, want)
	}

	due()
	waitFor(t, "a second run for the cases left", 20*time.Second, func() bool { d, _ := runs(); return d == 2 })
	waitFor(t, "every case answered and handled", 5*time.Second, func() bool { return watermark() == "c1@2,c2@2,c3@2,c4@2" })

	due()
	time.Sleep(1500 * time.Millisecond) // several ticks
	if _, total := runs(); total != 2 {
		t.Fatalf("with every case handled no further run may start, got %d runs", total)
	}
}
