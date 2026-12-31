package engines

import (
	"bytes"
	"os"
	"sync"
	"testing"
	"time"
)

// Two that save at once neither fail nor mix their documents (#1049).
func TestFileCacheSavesSideBySide(t *testing.T) {
	c := &FileCache{Dir: t.TempDir()}
	const url = "https://example.org/engines.json"
	var wg sync.WaitGroup
	for i := range 40 {
		wg.Go(func() {
			// Different lengths: a shared temporary file would show a tail.
			body := bytes.Repeat([]byte{byte('a' + i%26)}, 1000+i*500)
			if err := c.Save(t.Context(), url, body, time.Now()); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	body, _, err := c.Load(t.Context(), url)
	if err != nil || len(body) == 0 {
		t.Fatalf("nothing stored: %v", err)
	}
	if n := bytes.Count(body, body[:1]); n != len(body) {
		t.Error("the stored document is a mix of two")
	}
	left, err := os.ReadDir(c.Dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(left) != 1 {
		t.Errorf("%d files in the cache, want the document alone", len(left))
	}
}
