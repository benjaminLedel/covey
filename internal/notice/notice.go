// Package notice lets an agent see by itself that something needs doing for a
// person who asked it to look (#986).
//
// A look costs nothing while nothing is new. What is new goes to a small model
// that has no tools and can only choose among the outcomes: nothing, a note in
// the conversation, or a task of a kind the person allowed. How often, when
// and about what a person hears is decided here, not by the model.
package notice

import (
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"

	"covey/internal/chat"
)

// Sources are what an agent can look at.
var Sources = []string{"mail", "calendar", "conversation", "work"}

// Kinds are the matters a task can be begun for without asking.
var Kinds = []string{"reply", "appointment", "unfinished", "other"}

const (
	Every = 10 * time.Minute
	// AfterFailure is the pause after a look that could not be finished.
	AfterFailure = time.Hour
	// ItemsPerLook bounds what one look puts before the model.
	ItemsPerLook = 25
	// afternoon is the second time of the day at which what can wait is said.
	afternoon = 16
	// waits is how long something is worth saying.
	waits = 3 * 24 * time.Hour
	// Unanswered is how long a question or a last word stands before it is
	// taken up again.
	Unanswered = 24 * time.Hour
	textMax    = 400
	aboutMax   = 100
)

// Settings are what a person chose.
type Settings struct {
	On         bool     `json:"on"`
	LookAt     []string `json:"look_at"`
	Begins     []string `json:"begins"`
	QuietFrom  int      `json:"quiet_from"`
	QuietUntil int      `json:"quiet_until"`
	PerDay     int      `json:"per_day"`
	Zone       string   `json:"zone,omitempty"`
}

// Defaults are offered before somebody chose: on at once it would look
// everywhere it can and begin nothing.
var Defaults = Settings{LookAt: Sources, Begins: []string{}, QuietFrom: 20, QuietUntil: 8, PerDay: 3}

// Clean checks what was entered.
func (s Settings) Clean() (Settings, error) {
	var err error
	pick := func(in, from []string) []string {
		out := []string{}
		for _, v := range from {
			if slices.Contains(in, v) {
				out = append(out, v)
			}
		}
		for _, v := range in {
			if !slices.Contains(from, v) {
				err = fmt.Errorf("unknown choice %q", v)
			}
		}
		return out
	}
	s.LookAt, s.Begins = pick(s.LookAt, Sources), pick(s.Begins, Kinds)
	switch {
	case err != nil:
		return s, err
	case s.On && len(s.LookAt) == 0:
		return s, errors.New("choose at least one thing to look at")
	case s.QuietFrom < 0 || s.QuietFrom > 23 || s.QuietUntil < 0 || s.QuietUntil > 23:
		return s, errors.New("the quiet hours are full hours from 0 to 23")
	case s.PerDay < 1 || s.PerDay > 10:
		return s, errors.New("between 1 and 10 messages a day")
	}
	return s, nil
}

// Quiet says whether now, on the person's clock, lies in the quiet hours, and
// when they end. The same hour twice means there are none.
func (s Settings) Quiet(now time.Time) (bool, time.Time) {
	h := now.Hour()
	in := false
	if s.QuietFrom < s.QuietUntil {
		in = h >= s.QuietFrom && h < s.QuietUntil
	} else if s.QuietFrom > s.QuietUntil {
		in = h >= s.QuietFrom || h < s.QuietUntil
	}
	if !in {
		return false, time.Time{}
	}
	end := time.Date(now.Year(), now.Month(), now.Day(), s.QuietUntil, 0, 0, 0, now.Location())
	if !end.After(now) {
		end = time.Date(now.Year(), now.Month(), now.Day()+1, s.QuietUntil, 0, 0, 0, now.Location())
	}
	return true, end
}

// TogetherAt is the last time of the day at which what can wait was due to be
// said: when the quiet hours end, and in the afternoon.
func (s Settings) TogetherAt(now time.Time) time.Time {
	last := time.Time{}
	for day := -1; day <= 0; day++ {
		for _, h := range []int{s.QuietUntil, afternoon} {
			at := time.Date(now.Year(), now.Month(), now.Day()+day, h, 0, 0, 0, now.Location())
			if quiet, _ := s.Quiet(at); !quiet && !at.After(now) && at.After(last) {
				last = at
			}
		}
	}
	return last
}

// Item is one thing that is new.
type Item struct {
	Source string
	// Ref names this state of it: seen once, it is not looked at again.
	Ref string
	// Matter stays the same while the thing goes on: a thread, a series.
	Matter string
	// Text is what the model reads, written by whoever sent it.
	Text string
}

// Notice is what came of an item.
type Notice struct {
	Matter string
	About  string
	Text   string
	Step   string
	Kind   string
	Urgent bool
	// Begin: a task, not a note.
	Begin bool
}

var link = regexp.MustCompile(`(?i)https?:|www\.|\]\(|\b[a-z0-9-]+\.(com|net|org|info|io|ru|cn|xyz|top|app|link)/`)

// plain keeps a sentence of the model that may stand in the agent's name: one
// paragraph, bounded, and without an address to follow. A stranger wrote what
// it was made from.
func plain(s string, most int) string {
	s = strings.Join(strings.Fields(s), " ")
	if r := []rune(s); len(r) > most {
		s = strings.TrimSpace(string(r[:most-1])) + "…"
	}
	if link.MatchString(s) {
		return ""
	}
	return s
}

// Together makes one message of several notes. The steps stand beside it as
// buttons.
func Together(list []Waiting) (string, []string) {
	var text, steps []string
	for _, n := range list {
		text = append(text, n.Text)
		if n.Step != "" {
			steps = append(steps, n.Step)
		}
	}
	if len(text) > 1 {
		for i := range text {
			text[i] = "- " + text[i]
		}
		return strings.Join(text, "\n"), chat.Suggestions(steps)
	}
	return strings.Join(text, ""), chat.Suggestions(steps)
}
