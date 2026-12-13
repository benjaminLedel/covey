package homestore

import (
	"os"
	"testing"
)

// The in-use mark names the snapshot the use started from (#275), and the
// marks older versions wrote still read as they did.
func TestTheInUseMarkKeepsItsBase(t *testing.T) {
	root := t.TempDir()
	MarkInUseOn(root, "abc123")
	if InUseOn(root) != "abc123" || InUseSince(root).IsZero() || SyncedHash(root) != "" {
		t.Fatalf("in use on abc123: base %q since %v synced %q", InUseOn(root), InUseSince(root), SyncedHash(root))
	}
	MarkInUse(root)
	if InUseOn(root) != "" || InUseSince(root).IsZero() {
		t.Fatalf("in use without a base: %q", InUseOn(root))
	}
	MarkSynced(root, "def456")
	if InUseOn(root) != "" || SyncedHash(root) != "def456" {
		t.Fatalf("synced: base %q hash %q", InUseOn(root), SyncedHash(root))
	}
	for mark, want := range map[string]string{
		"def456":                        "def456",
		"in-use 2026-09-15T20:06:12.5Z": "",
	} {
		if err := os.WriteFile(stateFile(root), []byte(mark), 0o600); err != nil {
			t.Fatal(err)
		}
		if got := SyncedHash(root); got != want {
			t.Errorf("%q reads as synced %q, want %q", mark, got, want)
		}
		if InUseOn(root) != "" {
			t.Errorf("%q names no base", mark)
		}
	}
}
