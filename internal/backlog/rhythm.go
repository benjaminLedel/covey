package backlog

import (
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	// A rhythm's zone is read from the IANA database, which the image need
	// not carry.
	_ "time/tzdata"
)

// Rhythm is when something repeats (#957). Exactly one of the forms is set:
// Every (a distance), Days (every n days), Weekdays or MonthDay.
type Rhythm struct {
	Every    time.Duration  `json:"-"`
	Days     int            `json:"days,omitempty"`
	Weekdays []time.Weekday `json:"weekdays,omitempty"` // 0 = Sunday
	MonthDay int            `json:"month_day,omitempty"`
	// Clock is the time of day, "HH:MM"; empty only with Every.
	Clock string `json:"clock,omitempty"`
}

const (
	// rhythmMin is the shortest interval: what has to be looked at more often
	// is a heartbeat with a cheap check, which a person sets up.
	rhythmMin     = 15 * time.Minute
	rhythmMaxDays = 366
	rhythmClock   = "09:00"
)

var (
	rhythmDistance = regexp.MustCompile(`^(\d{1,5})(m|h|d|w)$`)
	weekdayNames   = []string{"sun", "mon", "tue", "wed", "thu", "fri", "sat"}
)

var errRhythm = errors.New(`"every" is not understood — a distance ("30m", "2h"), days with a time ("day 09:00", "2d 09:00"), ` +
	`weekdays ("weekdays 09:00", "mon,thu 09:00") or a day of the month ("month 1 09:00")`)

// ParseRhythm reads how often something repeats:
//
//	30m · 2h                       a distance, at least 15 minutes
//	day 09:00 · 2d 09:00 · 1w      every n days
//	weekdays 09:00 · mon,thu 09:00 on weekdays
//	month 1 09:00                  on a day of the month; the last one where
//	                               the month is shorter
//
// Without a time of day it is 09:00.
func ParseRhythm(s string) (Rhythm, error) {
	f := strings.Fields(strings.ToLower(strings.ReplaceAll(s, ", ", ",")))
	if len(f) > 0 && f[0] == "every" {
		f = f[1:]
	}
	if len(f) == 0 {
		return Rhythm{}, errRhythm
	}
	r := Rhythm{Clock: rhythmClock}
	if last := f[len(f)-1]; strings.Contains(last, ":") {
		t, err := time.Parse("15:04", last)
		if err != nil {
			return Rhythm{}, errRhythm
		}
		r.Clock, f = t.Format("15:04"), f[:len(f)-1]
		if len(f) > 0 && f[len(f)-1] == "at" {
			f = f[:len(f)-1]
		}
		if len(f) == 0 {
			return Rhythm{}, errRhythm
		}
		if m := rhythmDistance.FindStringSubmatch(f[0]); m != nil && (m[2] == "m" || m[2] == "h") {
			return Rhythm{}, errRhythm
		}
	}
	if f[0] == "month" {
		if len(f) != 2 {
			return Rhythm{}, errRhythm
		}
		n, err := strconv.Atoi(strings.TrimSuffix(f[1], "."))
		if err != nil || n < 1 || n > 31 {
			return Rhythm{}, errRhythm
		}
		r.MonthDay = n
		return r, nil
	}
	if len(f) != 1 {
		return Rhythm{}, errRhythm
	}
	if m := rhythmDistance.FindStringSubmatch(f[0]); m != nil {
		n, _ := strconv.Atoi(m[1])
		switch m[2] {
		case "w":
			n *= 7
			fallthrough
		case "d":
			if n < 1 || n > rhythmMaxDays {
				return Rhythm{}, fmt.Errorf("every %s: between a day and a year", f[0])
			}
			r.Days = n
			return r, nil
		case "h":
			n *= 60
		}
		every := time.Duration(n) * time.Minute
		if every < rhythmMin || every > rhythmMaxDays*24*time.Hour {
			return Rhythm{}, fmt.Errorf("every %s: at least %d minutes and at most a year", f[0], int(rhythmMin.Minutes()))
		}
		return Rhythm{Every: every}, nil
	}
	switch f[0] {
	case "day", "daily":
		r.Days = 1
		return r, nil
	case "weekday", "weekdays":
		r.Weekdays = []time.Weekday{1, 2, 3, 4, 5}
		return r, nil
	}
	for _, name := range strings.Split(f[0], ",") {
		day := -1
		for i, short := range weekdayNames {
			if name == short || name == strings.ToLower(time.Weekday(i).String()) {
				day = i
			}
		}
		if day < 0 {
			return Rhythm{}, errRhythm
		}
		if !slices.Contains(r.Weekdays, time.Weekday(day)) {
			r.Weekdays = append(r.Weekdays, time.Weekday(day))
		}
	}
	slices.Sort(r.Weekdays)
	return r, nil
}

// String is the form ParseRhythm reads back.
func (r Rhythm) String() string {
	switch {
	case r.Every > 0 && r.Every%time.Hour == 0:
		return fmt.Sprintf("%dh", r.Every/time.Hour)
	case r.Every > 0:
		return fmt.Sprintf("%dm", r.Every/time.Minute)
	case r.Days == 1:
		return "day " + r.Clock
	case r.Days > 1:
		return fmt.Sprintf("%dd %s", r.Days, r.Clock)
	case r.MonthDay > 0:
		return fmt.Sprintf("month %d %s", r.MonthDay, r.Clock)
	case slices.Equal(r.Weekdays, []time.Weekday{1, 2, 3, 4, 5}):
		return "weekdays " + r.Clock
	}
	names := make([]string, len(r.Weekdays))
	for i, d := range r.Weekdays {
		names[i] = weekdayNames[d]
	}
	return strings.Join(names, ",") + " " + r.Clock
}

// First is the first time after now, in the zone of now.
func (r Rhythm) First(now time.Time) time.Time { return r.after(now, 0) }

// Next is the time after a run at now. Every n days counts from the day of
// that run.
func (r Rhythm) Next(now time.Time) time.Time { return r.after(now, r.Days) }

func (r Rhythm) after(now time.Time, skip int) time.Time {
	if r.Every > 0 {
		return now.Add(r.Every)
	}
	clock, err := time.Parse("15:04", r.Clock)
	if err != nil {
		clock, _ = time.Parse("15:04", rhythmClock)
	}
	at := func(days int) time.Time {
		return time.Date(now.Year(), now.Month(), now.Day()+days, clock.Hour(), clock.Minute(), 0, 0, now.Location())
	}
	if r.Days > 1 && skip > 0 {
		return at(skip)
	}
	for d := 0; ; d++ {
		if t := at(d); t.After(now) && r.on(t) {
			return t
		}
	}
}

func (r Rhythm) on(t time.Time) bool {
	switch {
	case r.MonthDay > 0:
		last := time.Date(t.Year(), t.Month()+1, 0, 0, 0, 0, 0, time.UTC).Day()
		return t.Day() == min(r.MonthDay, last)
	case len(r.Weekdays) > 0:
		return slices.Contains(r.Weekdays, t.Weekday())
	}
	return true
}

// ParseZone reads a person's zone as a client names it: "tz:<IANA name>" or
// "offset:<minutes east of UTC>". Empty is UTC.
func ParseZone(z string) (*time.Location, error) {
	if name, ok := strings.CutPrefix(z, "tz:"); ok {
		return time.LoadLocation(name)
	}
	if o, ok := strings.CutPrefix(z, "offset:"); ok {
		m, err := strconv.Atoi(o)
		if err != nil || m < -14*60 || m > 14*60 {
			return nil, errors.New("offset must be minutes between -840 and 840")
		}
		return time.FixedZone("", m*60), nil
	}
	return time.UTC, nil
}

// ClockIn is t on the clock of a zone; the server's where none is named or it
// cannot be read.
func ClockIn(t time.Time, zone string) time.Time {
	if zone != "" {
		if loc, err := ParseZone(zone); err == nil {
			return t.In(loc)
		}
	}
	return t.In(time.Local)
}
