package daemon

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"
)

type refusingBrowser struct{}

func (refusingBrowser) LiveFrame(context.Context, int) ([]byte, map[string]any, bool, error) {
	return nil, nil, false, nil
}
func (refusingBrowser) LiveInput(_ context.Context, e map[string]any) error {
	return errors.New("cannot type " + e["text"].(string))
}

// TestBrowserHold: the agent's action waits while held, goes on at the
// release, gives up after its patience, and a hold nobody renews ends.
func TestBrowserHold(t *testing.T) {
	ctx := context.Background()
	var h browserHold
	if !h.wait(ctx, 0) {
		t.Fatal("a free browser was held back")
	}
	h.set(time.Minute)
	if h.wait(ctx, 20*time.Millisecond) {
		t.Fatal("went on although held")
	}
	time.AfterFunc(20*time.Millisecond, func() { h.set(0) })
	if !h.wait(ctx, 5*time.Second) {
		t.Fatal("did not go on at the release")
	}
	h.set(30 * time.Millisecond)
	if !h.wait(ctx, 5*time.Second) {
		t.Fatal("a hold nobody renews must end")
	}

	// The steps name the place, not what is typed.
	h.begin("type", json.RawMessage(`{"selector":"#pw","text":"hunter2"}`))(false)
	got := h.recent()
	raw, _ := json.Marshal(got)
	if len(got) != 1 || got[0].Target != "#pw" || got[0].State != "failed" || strings.Contains(string(raw), "hunter2") {
		t.Fatalf("steps %s", raw)
	}
	h.begin("navigate", json.RawMessage(`{"url":"https://example.org"}`))(true)
	if got := h.recent(); len(got) != 1 || got[0].State != "ok" {
		t.Fatalf("a new page starts a new list: %v", got)
	}
}

// TestLiveInputErrorIsQuiet: an error that quotes what was typed does not
// leave the sandbox.
func TestLiveInputErrorIsQuiet(t *testing.T) {
	old := LiveBrowserSource
	defer func() { LiveBrowserSource = old }()
	LiveBrowserSource = func() (LiveBrowser, bool) { return refusingBrowser{}, true }
	rep := (&Client{}).answerBrowser(context.Background(), RequestBrowser{Op: BrowserOpInput,
		Input: map[string]any{"type": "text", "text": "hunter2"}})
	if rep.Error == "" || strings.Contains(rep.Error, "hunter2") {
		t.Fatalf("error %q", rep.Error)
	}
}
