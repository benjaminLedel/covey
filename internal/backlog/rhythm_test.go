package backlog

import (
	"testing"
	"time"
)

func TestRhythm(t *testing.T) {
	berlin, err := time.LoadLocation("Europe/Berlin")
	if err != nil {
		t.Fatal(err)
	}
	// A Wednesday.
	now := time.Date(2030, 1, 30, 14, 5, 0, 0, berlin)
	for _, c := range []struct{ in, form, first, next string }{
		{"30m", "30m", "01-30 14:35", "01-30 14:35"},
		{"every 2h", "2h", "01-30 16:05", "01-30 16:05"},
		{"90m", "90m", "01-30 15:35", "01-30 15:35"},
		{"day", "day 09:00", "01-31 09:00", "01-31 09:00"},
		{"daily at 18:30", "day 18:30", "01-30 18:30", "01-30 18:30"},
		{"2d 09:00", "2d 09:00", "01-31 09:00", "02-01 09:00"},
		{"1w 15:00", "7d 15:00", "01-30 15:00", "02-06 15:00"},
		{"weekdays 09:00", "weekdays 09:00", "01-31 09:00", "01-31 09:00"},
		{"Thursday, Monday 8:15", "mon,thu 08:15", "01-31 08:15", "01-31 08:15"},
		{"wed 14:05", "wed 14:05", "02-06 14:05", "02-06 14:05"},
		{"month 1", "month 1 09:00", "02-01 09:00", "02-01 09:00"},
		{"month 30 09:00", "month 30 09:00", "02-28 09:00", "02-28 09:00"},
	} {
		r, err := ParseRhythm(c.in)
		if err != nil {
			t.Errorf("%q: %v", c.in, err)
			continue
		}
		if r.String() != c.form {
			t.Errorf("%q reads as %q, want %q", c.in, r, c.form)
		}
		if again, err := ParseRhythm(r.String()); err != nil || again.String() != c.form {
			t.Errorf("%q does not read back: %v, %v", c.form, again, err)
		}
		if got := r.First(now).Format("01-02 15:04"); got != c.first {
			t.Errorf("%q first at %s, want %s", c.in, got, c.first)
		}
		if got := r.Next(now).Format("01-02 15:04"); got != c.next {
			t.Errorf("%q next at %s, want %s", c.in, got, c.next)
		}
	}
	for _, bad := range []string{"", "5m", "0d", "2h 09:00", "someday", "mon,someday 09:00", "month 32", "month", "09:00", "day 25:00", "400d", "99999h", "mon tue wed"} {
		if r, err := ParseRhythm(bad); err == nil {
			t.Errorf("%q reads as %q", bad, r)
		}
	}
	// Nine o'clock stays nine o'clock over the change to summer time.
	r, _ := ParseRhythm("day 09:00")
	before := time.Date(2030, 3, 30, 10, 0, 0, 0, berlin)
	if got := r.Next(before); got.Hour() != 9 || got.Sub(before) != 22*time.Hour {
		t.Errorf("over the clock change: %v", got)
	}
}
