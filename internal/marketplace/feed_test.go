package marketplace

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

type oneCopy struct{ body []byte }

func (c *oneCopy) Load(context.Context, string) ([]byte, time.Time, error) {
	return c.body, time.Now().Add(-time.Minute), nil
}

func (c *oneCopy) Save(_ context.Context, _ string, body []byte, _ time.Time) error {
	c.body = body
	return nil
}

func restarted(url string, wait time.Duration) *Feed[string] {
	return &Feed[string]{URL: url, WaitFirst: wait, Store: &oneCopy{body: []byte("before the upgrade")},
		Parse: func(b []byte) (*string, error) { s := string(b); return &s, nil }}
}

func answer(t *testing.T, f *Feed[string]) string {
	t.Helper()
	doc, _, _ := f.Get(context.Background())
	if doc == nil {
		t.Fatal("the stored copy stands whatever the server does")
	}
	return *doc
}

func TestFirstGetWaitsForItsOwnFetch(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		time.Sleep(50 * time.Millisecond)
		_, _ = w.Write([]byte("after the upgrade"))
	}))
	defer srv.Close()

	// Every agent kept warm asks at the same moment; none of them may slip
	// through on the stored copy.
	f := restarted(srv.URL, 5*time.Second)
	got := make(chan string, 5)
	for range cap(got) {
		go func() {
			doc, _, _ := f.Get(context.Background())
			got <- *doc
		}()
	}
	for range cap(got) {
		if s := <-got; s != "after the upgrade" {
			t.Fatalf("got the copy from before the restart: %q", s)
		}
	}
	// A page does not wait.
	if s := answer(t, restarted(srv.URL, 0)); s != "before the upgrade" {
		t.Fatalf("without WaitFirst the stored copy comes at once, got %q", s)
	}
}

func TestFirstGetDoesNotWaitForever(t *testing.T) {
	release := make(chan struct{})
	slow := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { <-release }))
	defer slow.Close()
	defer close(release)
	if s := answer(t, restarted(slow.URL, 20*time.Millisecond)); s != "before the upgrade" {
		t.Fatalf("got %q", s)
	}

	// A failed fetch ends the wait, and the next call does not wait again.
	down := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "down", http.StatusBadGateway)
	}))
	defer down.Close()
	f := restarted(down.URL, time.Minute)
	start := time.Now()
	answer(t, f)
	answer(t, f)
	if d := time.Since(start); d > 10*time.Second {
		t.Fatalf("waited %s for a server that had answered", d)
	}
}
