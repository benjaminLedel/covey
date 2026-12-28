package backlog

import (
	"testing"
	"time"
)

func TestLater(t *testing.T) {
	zone := time.FixedZone("here", 3600)
	now := time.Date(2030, 1, 30, 14, 0, 0, 0, zone)
	for in, want := range map[string]string{
		"30m":                  "2030-01-30T14:30:00+01:00",
		"3h":                   "2030-01-30T17:00:00+01:00",
		" 2D ":                 "2030-02-01T14:00:00+01:00",
		"1w":                   "2030-02-06T14:00:00+01:00",
		"2030-01-31T09:00":     "2030-01-31T09:00:00+01:00",
		"2030-01-31 09:00":     "2030-01-31T09:00:00+01:00",
		"2030-01-31T09:00:00Z": "2030-01-31T10:00:00+01:00",
		// Refused: too soon, over, too far, no time at all.
		"5m": "", "2030-01-30T09:00": "", "60w": "", "Friday": "", "": "", "-3h": "",
	} {
		got, err := Later(in, now)
		if want == "" {
			if err == nil {
				t.Errorf("%q was taken as %s", in, got)
			}
			continue
		}
		if err != nil || got.Format(time.RFC3339) != want {
			t.Errorf("%q: %s, %v, want %s", in, got.Format(time.RFC3339), err, want)
		}
	}
}
