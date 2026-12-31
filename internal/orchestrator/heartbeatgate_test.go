package orchestrator

import (
	"errors"
	"testing"
	"time"
)

func TestListsSomething(t *testing.T) {
	for _, c := range []struct {
		body string
		want bool
	}{
		{"", false},
		{"# Waiting for the customer\n\nChecked by the heartbeat, see [[project-acme]].\n", false},
		{"# Waiting\n\n- #12 asked on Monday\n", true},
		{"1. #12\n", true},
		{"- [x] #12 answered\n", false},
		{"- [x] #12 answered\n- [ ] #13\n", true},
		{"| Issue | Since |\n|---|---|\n", false},
		{"| Issue | Since |\n|---|---|\n| #12 | Monday |\n", true},
		{"---\n\nnothing at the moment\n", false},
	} {
		if got := listsSomething(c.body); got != c.want {
			t.Errorf("listsSomething(%q) = %v, want %v", c.body, got, c.want)
		}
	}
}

func TestOutageDue(t *testing.T) {
	since := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	// How often a heartbeat runs within a day while its check fails all along.
	runs := func(every time.Duration, days int) (n int, gaps []time.Duration) {
		var woken *time.Time
		for now := since; now.Before(since.AddDate(0, 0, days)); now = now.Add(every) {
			if outageDue(&since, woken, now) {
				at := now.Add(10 * time.Second) // noted a moment after the tick
				if woken != nil {
					gaps = append(gaps, now.Sub(*woken).Round(time.Hour))
				}
				woken, n = &at, n+1
			}
		}
		return n, gaps
	}
	if n, gaps := runs(5*time.Minute, 1); n > 7 || gaps[0] != time.Hour || gaps[1] != time.Hour || gaps[2] != 2*time.Hour {
		t.Fatalf("a five-minute heartbeat: %d runs a day, gaps %v", n, gaps)
	}
	if _, gaps := runs(time.Hour, 1); gaps[0] != time.Hour {
		t.Fatalf("an hourly heartbeat does not miss its hour by seconds: %v", gaps)
	}
	if n, _ := runs(24*time.Hour, 7); n != 7 {
		t.Fatalf("a daily heartbeat keeps its days: %d of 7", n)
	}
	before := since.Add(-time.Minute)
	if !outageDue(&since, &before, since.Add(time.Minute)) {
		t.Fatal("a wake from before the outage does not count")
	}
}

func TestOutageCause(t *testing.T) {
	if got := outageCause(errors.New("gitlab GET /issues: HTTP 502: <!DOCTYPE html>\n<html>")); got != "gitlab GET /issues: HTTP 502" {
		t.Fatalf("got %q", got)
	}
}
