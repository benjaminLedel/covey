package backlog

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	// LaterMin keeps it from becoming a polling loop; what is due sooner can
	// be waited for in the run.
	LaterMin = 10 * time.Minute
	laterMax = 366 * 24 * time.Hour
)

var distance = regexp.MustCompile(`^(\d{1,5})\s*(m|h|d|w)$`)

// Later reads until when a task is put off (#956): a distance
// ("30m", "3h", "2d", "1w") or a point in time. One without an offset is read
// in the zone of now.
func Later(s string, now time.Time) (time.Time, error) {
	s = strings.TrimSpace(s)
	var at time.Time
	if m := distance.FindStringSubmatch(strings.ToLower(s)); m != nil {
		n, _ := strconv.Atoi(m[1])
		switch m[2] {
		case "m":
			at = now.Add(time.Duration(n) * time.Minute)
		case "h":
			at = now.Add(time.Duration(n) * time.Hour)
		case "d":
			at = now.AddDate(0, 0, n)
		case "w":
			at = now.AddDate(0, 0, 7*n)
		}
	} else if t, err := time.Parse(time.RFC3339, s); err == nil {
		at = t
	} else {
		for _, layout := range []string{"2006-01-02T15:04:05", "2006-01-02T15:04", "2006-01-02 15:04"} {
			if t, err := time.ParseInLocation(layout, s, now.Location()); err == nil {
				at = t
				break
			}
		}
	}
	switch {
	case at.IsZero():
		return at, fmt.Errorf("%q is no time — use a distance (30m, 3h, 2d, 1w) or a point in time (2030-01-31T09:00)", s)
	case at.Before(now.Add(LaterMin)):
		return at, fmt.Errorf("%s is too soon, it is %s now — a follow-up needs at least %d minutes",
			at.Format(time.RFC3339), now.Format(time.RFC3339), int(LaterMin.Minutes()))
	case at.After(now.Add(laterMax)):
		return at, fmt.Errorf("%s is more than a year away", at.Format(time.RFC3339))
	}
	return at.In(now.Location()), nil
}
