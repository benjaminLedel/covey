package orchestrator

import (
	"strings"
	"testing"

	"covey/internal/backlog"

	"github.com/google/uuid"
)

// A parked duplicate tells the agent that its question is already with a
// person, so that the next run does not put it into the inbox again.
func TestDuplicateTaskMessage(t *testing.T) {
	id := uuid.New()
	parked := duplicateTaskMessage(backlog.Task{ID: id, Title: "educa #866: Zugangsdaten", State: backlog.StateBlocked}, "engineer-3")
	for _, want := range []string{id.String(), "educa #866: Zugangsdaten", "waiting for a person", "Do not ask again", "add_note"} {
		if !strings.Contains(parked, want) {
			t.Errorf("message for a parked duplicate lacks %q: %s", want, parked)
		}
	}
	open := duplicateTaskMessage(backlog.Task{ID: id, Title: "educa #866", State: backlog.StateOpen}, "engineer-3")
	if strings.Contains(open, "waiting for a person") {
		t.Errorf("an open duplicate is not waiting for anyone: %s", open)
	}
}
