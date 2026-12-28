package daemon

import (
	"context"
	"fmt"
	"log/slog"
	"strings"
	"testing"
	"time"
)

type jarBrowser struct {
	LiveBrowser
	jar   map[string][]byte
	block chan struct{}
}

func (b *jarBrowser) SessionsFrom(func(context.Context) (map[string][]byte, error)) {}
func (b *jarBrowser) SessionSite(context.Context) (string, error)                   { return "example.org", nil }
func (b *jarBrowser) DropSession(context.Context, string) error                     { return nil }
func (b *jarBrowser) Sessions(context.Context, []string) (map[string][]byte, error) {
	if b.block != nil {
		b.block <- struct{}{}
		<-b.block
	}
	return b.jar, nil
}

// TestChangedSessions: only what is kept and has changed goes back, and one
// signed out of while the browser is asked does not return.
func TestChangedSessions(t *testing.T) {
	b := &jarBrowser{jar: map[string][]byte{"example.org": []byte(`"a"`), "example.net": []byte(`"b"`)}}
	old := LiveBrowserSource
	LiveBrowserSource = func() (LiveBrowser, bool) { return b, true }
	t.Cleanup(func() { LiveBrowserSource = old })
	c, ctx := NewClient("", "", "", "", slog.New(slog.DiscardHandler)), context.Background()

	if got := c.changedSessions(ctx); got != nil {
		t.Fatalf("nothing is kept: %#v", got)
	}
	if got := c.changedSessions(ctx, "example.org"); len(got) != 1 || string(got["example.org"]) != `"a"` {
		t.Fatalf("signed in: %#v", got)
	}
	if got := c.changedSessions(ctx); len(got) != 0 {
		t.Fatalf("unchanged: %#v", got)
	}
	b.jar["example.org"] = []byte(`"c"`)
	if got := c.changedSessions(ctx); string(got["example.org"]) != `"c"` {
		t.Fatalf("renewed: %#v", got)
	}

	b.jar["example.org"], b.block = []byte(`"d"`), make(chan struct{})
	done := make(chan Sessions)
	go func() { done <- c.changedSessions(ctx) }()
	<-b.block
	// The lock is free meanwhile: a browser that starts needs it.
	dropped := make(chan struct{})
	go func() { _ = c.dropSite(ctx, "example.org"); close(dropped) }()
	select {
	case <-dropped:
	case <-time.After(5 * time.Second):
		t.Fatal("the lock is held while the browser is asked")
	}
	b.block <- struct{}{}
	if got := <-done; len(got) != 0 {
		t.Fatalf("signed out of meanwhile: %#v", got)
	}

	b.block = nil
	c.changedSessions(ctx, "example.org")
	delete(b.jar, "example.org")
	if got := c.changedSessions(ctx); len(got) != 1 || got["example.org"] != nil {
		t.Fatalf("ended by the site: %#v", got)
	}
	in := InjectSessions{Sessions: Sessions{"example.org": []byte(`"Kranich"`)}}
	if s := fmt.Sprintf("%v %+v %#v", in, in, in); strings.Contains(s, "Kranich") {
		t.Errorf("printed: %s", s)
	}
}
