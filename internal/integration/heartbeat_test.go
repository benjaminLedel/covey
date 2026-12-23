package integration

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/benjaminLedel/covey-plugin-sdk/target"
)

type heartbeatSignatureTestSystem struct{}

var heartbeatSignatureState struct {
	sync.Mutex
	sig string
}

func init() {
	target.Register(target.Descriptor{
		Name: "heartbeatsigtest", Kind: "builtin", NoCredentials: true,
		System: heartbeatSignatureTestSystem{},
	})
}

func (heartbeatSignatureTestSystem) Name() string { return "heartbeatsigtest" }
func (heartbeatSignatureTestSystem) ActionSubject(action string, _ json.RawMessage) string {
	return "heartbeatsigtest:" + action
}
func (heartbeatSignatureTestSystem) Execute(context.Context, string, json.RawMessage, target.Credential) (any, error) {
	return nil, nil
}
func (heartbeatSignatureTestSystem) PromptDoc() string { return "" }
func (heartbeatSignatureTestSystem) HasWork(context.Context, target.Credential) (bool, error) {
	return true, nil
}
func (heartbeatSignatureTestSystem) HasWorkSigned(context.Context, target.Credential, string) (bool, string, error) {
	heartbeatSignatureState.Lock()
	defer heartbeatSignatureState.Unlock()
	return true, heartbeatSignatureState.sig, nil
}

// Only "write" changes the state in this system — like a comment in GitLab.
// "read" leaves it as it is, so a run consisting only of it must not advance
// the watermark (target.SignatureWriter).
func (heartbeatSignatureTestSystem) WritesWorkSignature(subject string) bool {
	return subject == "heartbeatsigtest:write"
}

// TestHeartbeat checks the schedule trigger from spec/03: HEARTBEAT.md is
// materialized on save, does not fire immediately, then periodically creates a
// backlog task (origin=heartbeat) and is cleaned up when the entry is removed.
func TestHeartbeat(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()

	agent, err := s.registry.Create(ctx, s.orgID, "puls", "Puls-Agent", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":      "# Puls-Agent",
		"HEARTBEAT.md": "- alle: 1s titel: Puls aufgabe: Melde dich. [mock:result ok]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}

	// Baseline: a freshly saved heartbeat does not fire immediately.
	tasks, err := s.backlog.ListByAgent(ctx, agent.ID, true)
	if err != nil {
		t.Fatal(err)
	}
	if len(tasks) != 0 {
		t.Fatalf("no immediate firing expected, backlog: %+v", tasks)
	}

	// Once the interval has elapsed, the tick creates the task.
	waitFor(t, "heartbeat task appears", 15*time.Second, func() bool {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Origin == "heartbeat" && task.Title == "Puls" {
				return true
			}
		}
		return false
	})

	// Monitoring view: schedule and next run are consistent.
	hbs, err := s.registry.Heartbeats(ctx, agent.ID)
	if err != nil {
		t.Fatal(err)
	}
	if len(hbs) != 1 || hbs[0].Name != "Puls" {
		t.Fatalf("expected one heartbeat 'Puls': %+v", hbs)
	}
	if hbs[0].EverySeconds == nil || *hbs[0].EverySeconds != 1 {
		t.Fatalf("expected every_seconds=1: %+v", hbs[0])
	}
	if !hbs[0].NextRun.After(hbs[0].LastFiredAt) {
		t.Fatalf("next_run must lie after last_fired: %+v", hbs[0])
	}

	// A broken HEARTBEAT.md produces no new version.
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":      "# Puls-Agent",
		"HEARTBEAT.md": "- alle: 1s aufgabe: titel fehlt",
	}, &s.adminID); err == nil {
		t.Fatal("SaveConfig with a broken HEARTBEAT.md must fail")
	}

	// Removing the entry: the materialization is cleaned up.
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md": "# Puls-Agent",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := s.pool.QueryRow(ctx,
		"SELECT COUNT(*) FROM agent_heartbeats WHERE agent_id=$1", agent.ID).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 0 {
		t.Fatalf("agent_heartbeats not cleaned up: %d entries", n)
	}
}

// TestHeartbeatManualFire checks the manual trigger (POST …/heartbeats/
// {name}/fire): it fires immediately regardless of the schedule, deduplicates
// against the open task of the last run, fires again after completion and
// rejects killed agents.
func TestHeartbeatManualFire(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()

	agent, err := s.registry.Create(ctx, s.orgID, "puls-manuell", "Puls manuell", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	// A 1h interval: the scheduler tick never fires by itself within the test window.
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":      "# Puls manuell",
		"HEARTBEAT.md": "- alle: 1h titel: Wochenpuls aufgabe: Melde dich. [mock:result ok]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}

	admin := login(t, s, "admin@test.local", "admin-passwort")
	fire := "/api/v1/agents/" + agent.ID.String() + "/heartbeats/Wochenpuls/fire"

	created := admin.expect(http.MethodPost, fire, nil, http.StatusOK)
	if created["origin"] != "heartbeat" || created["title"] != "Wochenpuls" {
		t.Fatalf("expected a heartbeat task, got %v", created)
	}

	// As long as the task is open, it does not fire again.
	admin.expect(http.MethodPost, fire, nil, http.StatusConflict)

	// An unknown heartbeat name → 404.
	admin.expect(http.MethodPost, "/api/v1/agents/"+agent.ID.String()+"/heartbeats/Nix/fire",
		nil, http.StatusNotFound)

	// After the task is completed (mock runtime), the trigger fires again.
	waitFor(t, "heartbeat task completed", 15*time.Second, func() bool {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Origin == "heartbeat" && task.State == "done" {
				return true
			}
		}
		return false
	})
	admin.expect(http.MethodPost, fire, nil, http.StatusOK)

	// A killed agent does not fire (the kill switch comes before the dedup).
	admin.expect(http.MethodPost, "/api/v1/agents/"+agent.ID.String()+"/kill", nil, http.StatusOK)
	conflict := admin.expect(http.MethodPost, fire, nil, http.StatusConflict)
	if msg, _ := conflict["error"].(string); !strings.Contains(msg, "stopped") {
		t.Fatalf("expected the kill error, got %v", conflict)
	}
}

// TestHeartbeatSignatureSurvivesAFailedRun covers the standstill that stopped a
// QA agent on covey.work: the signature the `nur-wenn` check fired on is
// remembered at DISPATCH. If that run then ends without a result, the state
// counts as seen anyway — and as long as nothing changes in the target system,
// no further heartbeat fires. The agent has consumed its own alarm clock without
// doing the work.
//
// The test drives the two halves the orchestrator connects: a heartbeat with a
// signature, and a task of that name that ends as failed. Afterwards the
// signature has to be released.
func TestHeartbeatSignatureSurvivesAFailedRun(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()

	agent, err := s.registry.Create(ctx, s.orgID, "puls-abbruch", "Puls Abbruch", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	// 1h: the scheduler must not fire alongside within the test window.
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":      "# Puls Abbruch",
		"HEARTBEAT.md": "- alle: 1h titel: Abnahme aufgabe: Nimm ab. [mock:fail Sub-Agent kaputt]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}

	// The state the check fired on — as the dispatch would have noted it.
	if _, err := s.pool.Exec(ctx,
		"UPDATE agent_heartbeats SET last_work_sig=$2 WHERE agent_id=$1 AND name='Abnahme'",
		agent.ID, "mr40!1692@815"); err != nil {
		t.Fatal(err)
	}

	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPost,
		"/api/v1/agents/"+agent.ID.String()+"/heartbeats/Abnahme/fire", nil, http.StatusOK)

	waitFor(t, "run ends as failed", 20*time.Second, func() bool {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Title == "Abnahme" && task.State == "failed" {
				return true
			}
		}
		return false
	})

	waitFor(t, "signature released", 10*time.Second, func() bool {
		var sig string
		if err := s.pool.QueryRow(ctx,
			"SELECT last_work_sig FROM agent_heartbeats WHERE agent_id=$1 AND name='Abnahme'",
			agent.ID).Scan(&sig); err != nil {
			return false
		}
		return sig == ""
	})
}

// The counterpart: a run that DID deliver a result keeps the suppression —
// otherwise the agent would be woken again for a state it deliberately left as
// it was, and would have to comment just to switch off its own alarm clock.
func TestHeartbeatSignatureStaysAfterASuccessfulRun(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()

	agent, err := s.registry.Create(ctx, s.orgID, "puls-fertig", "Puls fertig", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":      "# Puls fertig",
		"HEARTBEAT.md": "- alle: 1h titel: Abnahme aufgabe: Nimm ab. [mock:result abgenommen]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	const sig = "mr40!1688@900"
	if _, err := s.pool.Exec(ctx,
		"UPDATE agent_heartbeats SET last_work_sig=$2 WHERE agent_id=$1 AND name='Abnahme'",
		agent.ID, sig); err != nil {
		t.Fatal(err)
	}

	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPost,
		"/api/v1/agents/"+agent.ID.String()+"/heartbeats/Abnahme/fire", nil, http.StatusOK)

	waitFor(t, "run done", 20*time.Second, func() bool {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Title == "Abnahme" && task.State == "done" {
				return true
			}
		}
		return false
	})

	var got string
	if err := s.pool.QueryRow(ctx,
		"SELECT last_work_sig FROM agent_heartbeats WHERE agent_id=$1 AND name='Abnahme'",
		agent.ID).Scan(&got); err != nil {
		t.Fatal(err)
	}
	if got != sig {
		t.Fatalf("a completed run keeps the suppression, signature is now %q", got)
	}
}

// TestHeartbeatSignatureAdvancesAfterASuccessfulRun covers the self-comment
// loop: dispatch remembers the note id before work starts, then the agent's own
// comment changes it. Completion must advance the watermark to that handled
// state, otherwise the next interval treats the agent's own action as new work.
//
// The run therefore has to write something itself here — that is exactly what
// entitles it to the advance, see TestHeartbeatWatermarkKeptWithoutOwnWrite.
func TestHeartbeatSignatureAdvancesAfterASuccessfulRun(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()

	agent, err := s.registry.Create(ctx, s.orgID, "puls-wasserstand", "Puls Wasserstand", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":   "# Puls Wasserstand",
		"ACCESS.md": "- system: heartbeatsigtest scope: write,read",
		"HEARTBEAT.md": "- alle: 1h nur-wenn: heartbeatsigtest titel: Abnahme " +
			"aufgabe: Nimm ab. [mock:action heartbeatsigtest/write {}] [mock:result abgenommen]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	// Activation is opt-in (fail-closed), for the test plugin too.
	if _, err := s.pool.Exec(ctx, `INSERT INTO target_plugins (org_id, name, kind, enabled)
		VALUES ($1,'heartbeatsigtest','builtin',TRUE) ON CONFLICT DO NOTHING`, s.orgID); err != nil {
		t.Fatal(err)
	}
	const before = "issue15!23@41"
	if _, err := s.pool.Exec(ctx,
		"UPDATE agent_heartbeats SET last_work_sig=$2 WHERE agent_id=$1 AND name='Abnahme'",
		agent.ID, before); err != nil {
		t.Fatal(err)
	}
	heartbeatSignatureState.Lock()
	heartbeatSignatureState.sig = "issue15!23@42"
	heartbeatSignatureState.Unlock()

	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPost,
		"/api/v1/agents/"+agent.ID.String()+"/heartbeats/Abnahme/fire", nil, http.StatusOK)

	waitFor(t, "run done", 20*time.Second, func() bool {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Title == "Abnahme" && task.State == "done" {
				return true
			}
		}
		return false
	})

	// Written right after the task's last transition, not with it.
	waitFor(t, "the handled watermark to advance after a successful run", 10*time.Second, func() bool {
		var got string
		if err := s.pool.QueryRow(ctx,
			"SELECT last_work_sig FROM agent_heartbeats WHERE agent_id=$1 AND name='Abnahme'",
			agent.ID).Scan(&got); err != nil {
			t.Fatal(err)
		}
		return got == "issue15!23@42"
	})
}

// The counterpart to the advance: a run that wrote NOTHING in the target system
// must leave the watermark alone, however the state looks afterwards.
//
// Behind it is the race the watermark cannot resolve on its own. Between
// dispatch and completion a colleague or a human can write, and under a shared
// identity nothing distinguishes that from the agent's own comment. Whatever
// gets written into the watermark counts as handled — so a run that did not
// write itself must not touch it, otherwise it silently swallows exactly that
// foreign contribution and nobody is ever woken for it again.
func TestHeartbeatWatermarkKeptWithoutOwnWrite(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()

	agent, err := s.registry.Create(ctx, s.orgID, "puls-nurgelesen", "Puls nur gelesen", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":   "# Puls nur gelesen",
		"ACCESS.md": "- system: heartbeatsigtest scope: write,read",
		// Looks, finds nothing to do, ends silently — the deliberate case from
		// spec/03, not a failure.
		"HEARTBEAT.md": "- alle: 1h nur-wenn: heartbeatsigtest titel: Abnahme " +
			"aufgabe: Sieh nach. [mock:action heartbeatsigtest/read {}] [mock:result nichts zu tun]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	// Activation is opt-in (fail-closed), for the test plugin too.
	if _, err := s.pool.Exec(ctx, `INSERT INTO target_plugins (org_id, name, kind, enabled)
		VALUES ($1,'heartbeatsigtest','builtin',TRUE) ON CONFLICT DO NOTHING`, s.orgID); err != nil {
		t.Fatal(err)
	}
	const before = "issue15!23@41"
	if _, err := s.pool.Exec(ctx,
		"UPDATE agent_heartbeats SET last_work_sig=$2 WHERE agent_id=$1 AND name='Abnahme'",
		agent.ID, before); err != nil {
		t.Fatal(err)
	}
	// While the run is going, someone else comments — the state moves without
	// the agent having done anything.
	heartbeatSignatureState.Lock()
	heartbeatSignatureState.sig = "issue15!23@42"
	heartbeatSignatureState.Unlock()

	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPost,
		"/api/v1/agents/"+agent.ID.String()+"/heartbeats/Abnahme/fire", nil, http.StatusOK)

	waitFor(t, "run done", 20*time.Second, func() bool {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Title == "Abnahme" && task.State == "done" {
				return true
			}
		}
		return false
	})

	var got string
	if err := s.pool.QueryRow(ctx,
		"SELECT last_work_sig FROM agent_heartbeats WHERE agent_id=$1 AND name='Abnahme'",
		agent.ID).Scan(&got); err != nil {
		t.Fatal(err)
	}
	if got != before {
		t.Fatalf("a run without its own write must not swallow foreign activity, watermark is now %q", got)
	}
}

// TestHeartbeatWindow checks nur-zwischen: (#760): an entry whose window holds
// now fires, one whose window does not is not due at all — it creates no task
// and its last_fired_at stays where it was, so the first tick inside the
// window would fire it. The status view reports the same verdict.
func TestHeartbeatWindow(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()

	agent, err := s.registry.Create(ctx, s.orgID, "fenster", "Fenster-Agent", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	// Windows around the current UTC time; the zone is named so the test does
	// not depend on the database's TimeZone setting. Both may wrap midnight.
	now := time.Now().UTC()
	clock := func(d time.Duration) string { return now.Add(d).Format("15:04") }
	open := clock(-time.Hour) + "-" + clock(time.Hour)
	closed := clock(2*time.Hour) + "-" + clock(3*time.Hour)
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md": "# Fenster-Agent",
		"HEARTBEAT.md": "- alle: 1s nur-zwischen: " + open + " UTC titel: Offen aufgabe: Jetzt. [mock:result ok]\n" +
			"- alle: 1s nur-zwischen: " + closed + " UTC titel: Zu aufgabe: Später. [mock:result ok]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	var closedFiredBefore time.Time
	if err := s.pool.QueryRow(ctx,
		"SELECT last_fired_at FROM agent_heartbeats WHERE agent_id=$1 AND name='Zu'", agent.ID).Scan(&closedFiredBefore); err != nil {
		t.Fatal(err)
	}

	waitFor(t, "heartbeat inside its window fires", 15*time.Second, func() bool {
		tasks, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		for _, task := range tasks {
			if task.Origin == "heartbeat" && task.Title == "Offen" {
				return true
			}
		}
		return false
	})
	// Several ticks have passed by now; the closed one must still be silent.
	time.Sleep(2 * time.Second)
	tasks, err := s.backlog.ListByAgent(ctx, agent.ID, true)
	if err != nil {
		t.Fatal(err)
	}
	for _, task := range tasks {
		if task.Title == "Zu" {
			t.Fatalf("heartbeat outside its window fired: %+v", task)
		}
	}
	var closedFiredAfter time.Time
	if err := s.pool.QueryRow(ctx,
		"SELECT last_fired_at FROM agent_heartbeats WHERE agent_id=$1 AND name='Zu'", agent.ID).Scan(&closedFiredAfter); err != nil {
		t.Fatal(err)
	}
	if !closedFiredAfter.Equal(closedFiredBefore) {
		t.Fatalf("last_fired_at advanced outside the window: %v -> %v", closedFiredBefore, closedFiredAfter)
	}

	hbs, err := s.registry.Heartbeats(ctx, agent.ID)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]bool{}
	for _, hb := range hbs {
		got[hb.Name] = hb.InWindow
		if hb.Window == "" || hb.WindowZone != "UTC" {
			t.Errorf("status lost the window: %+v", hb)
		}
	}
	if !got["Offen"] || got["Zu"] {
		t.Fatalf("in_window wrong: %+v", got)
	}
}

// TestHeartbeatStandstillWake covers the standstill wake: a gated heartbeat
// skips an unchanged work backlog, but not forever. Once the backlog has stood
// still for StandstillAfter (default a day) since the agent was last woken, the
// heartbeat fires once more, with a note saying why; before that it keeps
// sleeping, and an unknown wake time starts the clock instead of firing.
func TestHeartbeatStandstillWake(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()

	agent, err := s.registry.Create(ctx, s.orgID, "puls-still", "Puls Stillstand", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md":   "# Puls Stillstand",
		"ACCESS.md": "- system: heartbeatsigtest scope: write,read",
		"HEARTBEAT.md": "- alle: 1s nur-wenn: heartbeatsigtest titel: Posteingang " +
			"aufgabe: Sieh nach. [mock:result nichts zu tun]",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `INSERT INTO target_plugins (org_id, name, kind, enabled)
		VALUES ($1,'heartbeatsigtest','builtin',TRUE) ON CONFLICT DO NOTHING`, s.orgID); err != nil {
		t.Fatal(err)
	}
	const sig = "mra15!2@77"
	heartbeatSignatureState.Lock()
	heartbeatSignatureState.sig = sig
	heartbeatSignatureState.Unlock()

	tasks := func() int {
		ts, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
		n := 0
		for _, task := range ts {
			if task.Title == "Posteingang" {
				n++
			}
		}
		return n
	}

	// The backlog is already known and the wake time unknown: the tick starts
	// the clock and does not fire.
	if _, err := s.pool.Exec(ctx,
		"UPDATE agent_heartbeats SET last_work_sig=$2, woken_at=NULL WHERE agent_id=$1",
		agent.ID, sig); err != nil {
		t.Fatal(err)
	}
	waitFor(t, "clock started", 15*time.Second, func() bool {
		var set bool
		s.pool.QueryRow(ctx, "SELECT woken_at IS NOT NULL FROM agent_heartbeats WHERE agent_id=$1", agent.ID).Scan(&set)
		return set
	})
	time.Sleep(3 * time.Second)
	if n := tasks(); n != 0 {
		t.Fatalf("an unchanged backlog inside the standstill window must not fire, %d tasks", n)
	}

	// Asleep for longer than a day on the same backlog: one wake, with the note.
	if _, err := s.pool.Exec(ctx,
		"UPDATE agent_heartbeats SET woken_at=now() - interval '25 hours' WHERE agent_id=$1",
		agent.ID); err != nil {
		t.Fatal(err)
	}
	waitFor(t, "standstill wake", 15*time.Second, func() bool { return tasks() > 0 })
	ts, _ := s.backlog.ListByAgent(ctx, agent.ID, true)
	var body string
	for _, task := range ts {
		if task.Title == "Posteingang" {
			body = task.Body
		}
	}
	if !strings.Contains(body, "Hinweis der Plattform") {
		t.Fatalf("the standstill wake must say why it fired: %q", body)
	}
	// The wake restarts the standstill clock (recorded right after the task).
	waitFor(t, "standstill clock restarted", 10*time.Second, func() bool {
		var recent bool
		s.pool.QueryRow(ctx,
			"SELECT woken_at > now() - interval '1 hour' FROM agent_heartbeats WHERE agent_id=$1",
			agent.ID).Scan(&recent)
		return recent
	})
}
