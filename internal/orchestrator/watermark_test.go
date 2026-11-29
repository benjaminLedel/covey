package orchestrator

import (
	"fmt"
	"sort"
	"strings"
	"testing"
)

// sig writes "<key>@<version>" entries the way target.WorkSignature does.
func sig(entries ...string) string {
	out := append([]string(nil), entries...)
	sort.Strings(out)
	return strings.Join(out, ",")
}

func cases(from, to int, version string) []string {
	var out []string
	for i := from; i <= to; i++ {
		out = append(out, fmt.Sprintf("t%02d@%s", i, version))
	}
	return out
}

// TestItemWatermarkCappedRuns is the case of #764: twelve cases wait, a run
// answers five and ends. The seven it left must stay new — and once a later
// run has worked them, everything counts as handled.
func TestItemWatermarkCappedRuns(t *testing.T) {
	waiting := sig(cases(1, 12, "a")...)

	// Run 1: cases 1–5 get a note, 6–12 are untouched.
	after1 := sig(append(cases(1, 5, "b"), cases(6, 12, "a")...)...)
	w1, ok := itemWatermark(waiting, "", after1)
	if !ok {
		t.Fatal("item signatures must be readable")
	}
	if want := sig(cases(1, 5, "b")...); w1 != want {
		t.Fatalf("only the worked cases are handled:\n got %s\nwant %s", w1, want)
	}
	if w1 == after1 {
		t.Fatal("the next tick must see a difference and fire")
	}

	// Run 2 fires on after1 (≠ w1) and works cases 6–10.
	after2 := sig(append(append(cases(1, 5, "b"), cases(6, 10, "c")...), cases(11, 12, "a")...)...)
	w2, _ := itemWatermark(after1, w1, after2)
	if want := sig(append(cases(1, 5, "b"), cases(6, 10, "c")...)...); w2 != want {
		t.Fatalf("earlier runs' cases stay handled, the new ones join:\n got %s\nwant %s", w2, want)
	}

	// Run 3 works the last two: nothing is left to wake for.
	after3 := sig(append(append(cases(1, 5, "b"), cases(6, 10, "c")...), cases(11, 12, "d")...)...)
	w3, _ := itemWatermark(after2, w2, after3)
	if w3 != after3 {
		t.Fatalf("with every case worked the watermark is the whole state:\n got %s\nwant %s", w3, after3)
	}
}

func TestItemWatermarkEdges(t *testing.T) {
	t.Run("a customer reply on a case handled earlier stays new", func(t *testing.T) {
		prior := sig("t01@b", "t02@b")
		fired := sig("t01@x", "t02@b", "t03@a") // t01 changed from outside, t03 arrived
		after := sig("t01@x", "t02@b", "t03@c") // the run worked only t03
		w, _ := itemWatermark(fired, prior, after)
		if want := sig("t01@b", "t02@b", "t03@c"); w != want {
			t.Fatalf("t01 keeps its handled version, so it wakes the agent again:\n got %s\nwant %s", w, want)
		}
	})
	t.Run("a case that arrived during the run stays new", func(t *testing.T) {
		w, _ := itemWatermark(sig("t01@a"), "", sig("t01@b", "t02@a"))
		if w != sig("t01@b") {
			t.Fatalf("got %s", w)
		}
	})
	t.Run("a case no longer waiting drops out", func(t *testing.T) {
		w, _ := itemWatermark(sig("t01@a", "t02@a"), sig("t02@a"), sig("t01@b"))
		if w != sig("t01@b") {
			t.Fatalf("got %s", w)
		}
	})
	t.Run("a signature that is no list of items falls back", func(t *testing.T) {
		if _, ok := itemWatermark("opaque-hash", "", "other-hash"); ok {
			t.Fatal("an opaque signature cannot be read item by item")
		}
	})
}
