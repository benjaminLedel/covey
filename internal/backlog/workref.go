package backlog

import (
	"context"
	"regexp"
	"strings"

	"github.com/google/uuid"
)

// A work reference is the issue or merge request a task is about, as the
// agent wrote it in the title: "educa/educa #866", "educa #866",
// "gitlab:issue13!1319". The duplicate protection for self-created tasks
// compared titles exactly, and an agent words the same item differently on
// every run ("#865: Deploy-CI ohne Migrationsschritt…", "#865: fuu-Deploy-CI
// …", "#865: Kein Migrationsschritt…"). Each wording was a new task, each one
// parked with the same question, and the person found the question four times
// in their inbox and answering one left three behind.
//
// The reference is what stays the same across wordings. Two titles name the
// same work when their references have the same sigil and number and their
// project paths agree: equal, or one the trailing part of the other
// ("educa" and "educa/educa"), since agents shorten the namespace. Two full
// paths that differ ("rub-medizin/educa" and "educa/educa") are different
// work. A bare "#12" without a project names nothing reliably and is ignored.
var workRefPattern = regexp.MustCompile(`([A-Za-z0-9_.:-]+(?:/[A-Za-z0-9_.-]+)*)\s*([#!])(\d+)\b`)

type workRef struct {
	path   string // lower case, without a "gitlab:"-style scheme
	sigil  string // "#" issue, "!" merge request
	number string
}

// parseWorkRef finds the first work reference in a title.
func parseWorkRef(title string) (workRef, bool) {
	m := workRefPattern.FindStringSubmatch(title)
	if m == nil {
		return workRef{}, false
	}
	path := strings.ToLower(strings.Trim(m[1], "/"))
	if i := strings.LastIndex(path, ":"); i >= 0 {
		path = path[i+1:]
	}
	if path == "" {
		return workRef{}, false
	}
	return workRef{path: path, sigil: m[2], number: m[3]}, true
}

func (a workRef) same(b workRef) bool {
	if a.sigil != b.sigil || a.number != b.number {
		return false
	}
	if a.path == b.path {
		return true
	}
	return strings.HasSuffix(a.path, "/"+b.path) || strings.HasSuffix(b.path, "/"+a.path)
}

// SameWork says whether two task titles name the same piece of work: the
// same title (ignoring case and surrounding space), or the same work
// reference.
func SameWork(a, b string) bool {
	if strings.EqualFold(strings.TrimSpace(a), strings.TrimSpace(b)) {
		return true
	}
	ra, okA := parseWorkRef(a)
	rb, okB := parseWorkRef(b)
	return okA && okB && ra.same(rb)
}

// OpenDuplicate returns the agent's non-terminal task that names the same
// work as title (SameWork), or nil. The duplicate protection for
// self-created tasks: an agent that creates the same task anew on every run
// would otherwise build itself a queue that never empties, and a person an
// inbox with the same question in it again and again.
//
// A task that comes later does not duplicate the one it comes from: except
// leaves that one out, uuid.Nil leaves out none.
func (s *Store) OpenDuplicate(ctx context.Context, agentID uuid.UUID, title string, except uuid.UUID) (*Task, error) {
	rows, err := s.pool.Query(ctx, `SELECT id, title, state FROM backlog_tasks
		WHERE agent_id=$1 AND state NOT IN ('done','failed','cancelled')
		  AND id <> $2
		ORDER BY created_at`, agentID, except)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var t Task
		if err := rows.Scan(&t.ID, &t.Title, &t.State); err != nil {
			return nil, err
		}
		if SameWork(t.Title, title) {
			return &t, nil
		}
	}
	return nil, rows.Err()
}
