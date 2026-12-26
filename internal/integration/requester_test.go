package integration

import (
	"context"
	"testing"
	"time"

	"covey/internal/backlog"
)

// TestATaskKnowsWhoGaveIt (#962): the person stays with the work through a
// colleague, a reminder and what repeats; work nobody gave has nobody.
func TestATaskKnowsWhoGaveIt(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent, mate := s.newSupportAgent("regular"), s.newSupportAgent("kollege")
	run := func(task backlog.Task, err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
		waitFor(t, task.Title, 20*time.Second, func() bool { return s.taskState(task.ID) == backlog.StateDone })
	}
	body := `[mock:action covey/create_task {"title":"Passed on","body":"[mock:result ok]","agent":"kollege"}]
[mock:action covey/create_task {"title":"Later","body":"x","not_before":"2h"}]
[mock:action covey/repeat {"title":"Weekly","body":"x","every":"7d 09:00"}] [mock:result ok]`
	run(s.backlog.CreateBy(ctx, s.orgID, agent.ID, s.adminID, "Given", body, "manual:admin@test.local", 3))

	find := func(tasks []backlog.Task, err error, title string) backlog.Task {
		t.Helper()
		for _, x := range tasks {
			if x.Title == title {
				return x
			}
		}
		t.Fatalf("no task %q (%v): %+v", title, err, tasks)
		return backlog.Task{}
	}
	mine, err := s.backlog.ListByAgent(ctx, agent.ID, true)
	theirs, err2 := s.backlog.ListByAgent(ctx, mate.ID, true)
	for _, x := range []backlog.Task{find(mine, err, "Given"), find(mine, err, "Later"), find(theirs, err2, "Passed on")} {
		if x.RequestedBy == nil || *x.RequestedBy != s.adminID || x.Requester == nil || *x.Requester == "" {
			t.Errorf("%s: requested by %v (%v)", x.Title, x.RequestedBy, x.Requester)
		}
	}
	list := s.routines(t, agent.ID)
	if len(list) != 1 || list[0].RequestedBy == nil || *list[0].RequestedBy != s.adminID {
		t.Fatalf("what repeats: %+v", list)
	}
	if x, err := s.backlog.RunRoutine(ctx, list[0], "regular"); err != nil || x.RequestedBy == nil || *x.RequestedBy != s.adminID {
		t.Errorf("its run: %+v, %v", x.RequestedBy, err)
	}
	if x, err := s.backlog.Create(ctx, s.orgID, mate.ID, "From outside", "x", "webhook:trigger", 3); err != nil || x.RequestedBy != nil {
		t.Errorf("a webhook's task is for %v, %v", x.RequestedBy, err)
	}
}
