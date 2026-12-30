package integration

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"covey/internal/backlog"
)

// TestWasmReplyNeedsApproval: a WebAssembly plugin reports one subject for the
// reply to a customer and the internal note. The rule on "_external" has to
// hold the first back and let the second through; before, it held neither.
func TestWasmReplyNeedsApproval(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	module := buildDemoWasm(t)

	var sent atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			sent.Add(1)
		}
		w.Header().Set("Content-Type", "application/json")
		w.Write([]byte(`{}`))
	}))
	defer upstream.Close()

	sum := sha256.Sum256(module)
	if _, err := s.targets.PutFromCatalog(ctx, s.orgID, "wasm", module, "test", "1.0.0", hex.EncodeToString(sum[:])); err != nil {
		t.Fatal(err)
	}
	if err := s.targets.SetEnabled(ctx, s.orgID, "demo", true); err != nil {
		t.Fatal(err)
	}
	agent := s.newSupportAgent("support")
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{
		"SOUL.md": "# Support", "ACCESS.md": "- system: demo scope: read,write",
	}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	for key, value := range map[string]string{"demo_token": "tok", "demo_url": upstream.URL} {
		s.secrets.Put(ctx, s.orgID, key, value)
		s.secrets.Assign(ctx, s.orgID, key, agent.ID)
	}
	if _, err := s.rails.Create(ctx, railRule(s.orgID, "require_approval", "demo:reply_external")); err != nil {
		t.Fatal(err)
	}

	note, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Note",
		`[mock:action demo/reply {"id":7,"body":"for colleagues","internal":true}]`, "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "the internal note goes through", 30*time.Second, func() bool {
		return s.taskState(note.ID) == backlog.StateDone
	})
	if sent.Load() != 1 {
		t.Fatalf("internal note sent %d times", sent.Load())
	}

	reply, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Reply",
		`[mock:action demo/reply {"id":7,"body":"for the customer","internal":false}]`, "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	waitFor(t, "the reply waits for approval", 30*time.Second, func() bool {
		return s.taskState(reply.ID) == backlog.StateBlocked
	})
	if sent.Load() != 1 {
		t.Fatal("the reply went out before the approval")
	}
	open, err := s.obs.ListApprovals(ctx, s.orgID, "pending")
	if err != nil || len(open) != 1 || open[0].Action != "demo:reply_external" {
		t.Fatalf("approvals = %+v, err = %v", open, err)
	}
	granted, err := s.obs.DecideApproval(ctx, s.orgID, open[0].ID, true, &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	s.orch.OnApprovalDecided(ctx, granted)
	waitFor(t, "the reply goes out once approved", 30*time.Second, func() bool {
		return s.taskState(reply.ID) == backlog.StateDone
	})
	if sent.Load() != 2 {
		t.Fatalf("after the approval: %d calls, want 2", sent.Load())
	}
}
