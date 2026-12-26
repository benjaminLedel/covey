package integration

import (
	"context"
	"net/http"
	"slices"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
)

// formBrowser has a form open that wants details of a person.
type formBrowser struct {
	fakeBrowser
	site   string
	wanted []string
	got    []map[string]string
}

func (b *formBrowser) FillPerson(ctx context.Context,
	lookup func(ctx context.Context, site string, fields []string) (map[string]string, error),
) (map[string]any, error) {
	b.mu.Lock()
	site, wanted := b.site, b.wanted
	b.mu.Unlock()
	d, err := lookup(ctx, site, wanted)
	if err != nil {
		return nil, err
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	b.got = append(b.got, d)
	return map[string]any{"filled": len(d)}, nil
}

// TestFormFilledInForWhoeverGaveTheTask (#962): the details are those of the
// person the task is for, used once they agreed to it for the site.
func TestFormFilledInForWhoeverGaveTheTask(t *testing.T) {
	const street = "Kranichweg 47"
	fake := &formBrowser{fakeBrowser: fakeBrowser{open: true}, site: "shop.example.org", wanted: []string{"first_name", "street", "birth_date"}}
	useBrowser(t, fake)
	s := newStack(t)
	ctx := context.Background()
	bo := s.mitglied(t, "bo@test.local", "Bo", "member", "bo-passwort-123")
	admin, his := login(t, s, "admin@test.local", "admin-passwort"), login(t, s, "bo@test.local", "bo-passwort-123")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "buyer", "Buyer", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Buyer"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	run := func(by *uuid.UUID, title, state string) backlog.Task {
		t.Helper()
		body := "[mock:action browser/fill_person {}] [mock:result filled in]"
		if state == "blocked" {
			body = "[mock:action browser/fill_person {}] [mock:block key=covey:details:Shop.example.org/street,first_name,birth_date question=To order the paper] [mock:result filled in]"
		}
		var task backlog.Task
		var err error
		if by == nil {
			task, err = s.backlog.Create(ctx, s.orgID, agent.ID, title, body, "webhook:trigger", 3)
		} else {
			task, err = s.backlog.CreateBy(ctx, s.orgID, agent.ID, *by, title, body, "manual", 3)
		}
		if err != nil {
			t.Fatal(err)
		}
		waitForOr(t, title+" is "+state, 20*time.Second, func() bool { return string(s.taskState(task.ID)) == state },
			func() string { return s.recordingSummary(agent.ID) })
		return task
	}
	filled := func() []map[string]string {
		fake.mu.Lock()
		defer fake.mu.Unlock()
		out := slices.Clone(fake.got)
		fake.got = nil
		return out
	}
	done := func(task backlog.Task) {
		t.Helper()
		waitForOr(t, task.Title+" went on", 20*time.Second, func() bool { return s.taskState(task.ID) == backlog.StateDone },
			func() string { return s.recordingSummary(agent.ID) })
	}

	// The administrator's own details are there and are no help to Bo's task.
	admin.expect(http.MethodPut, "/api/v1/me/details", map[string]any{"first_name": "Ada", "street": "Adlerweg 1"}, http.StatusNoContent)
	his.expect(http.MethodPut, "/api/v1/me/details", map[string]any{"password": "x"}, http.StatusBadRequest)
	first := run(&bo, "Order paper", "blocked")
	if got := filled(); len(got) != 0 {
		t.Fatalf("filled in without being asked: %v", got)
	}
	if got, err := s.backlog.Get(ctx, first.ID); err != nil || got.CorrelationKey == nil ||
		*got.CorrelationKey != "covey:details:shop.example.org/first_name,street,birth_date" {
		t.Fatalf("it waits for %v, %v", got.CorrelationKey, err)
	}

	// Only Bo agrees, with what was asked for and no more.
	path := "/api/v1/tasks/" + first.ID.String() + "/details"
	yes := map[string]any{"details": map[string]any{"first_name": "Bo", "street": street}}
	admin.expect(http.MethodPost, path, yes, http.StatusNotFound)
	his.expect(http.MethodPost, path, map[string]any{"details": map[string]any{"city": "Bonn"}}, http.StatusBadRequest)
	his.expect(http.MethodPost, path, map[string]any{"details": map[string]any{}}, http.StatusBadRequest)
	his.expect(http.MethodPost, path, yes, http.StatusNoContent)
	done(first)
	his.expect(http.MethodPost, path, yes, http.StatusConflict)

	// Once was once: the next task asks again. "Always" then holds for the
	// site, also for the field that was left empty.
	filled()
	second := run(&bo, "Order pens", "blocked")
	if got := filled(); len(got) != 0 {
		t.Fatalf("a consent for one task was used for another: %v", got)
	}
	his.expect(http.MethodPost, "/api/v1/tasks/"+second.ID.String()+"/details",
		map[string]any{"always": true, "details": yes["details"]}, http.StatusNoContent)
	done(second)
	filled()
	run(&bo, "Order ink", "done")
	if got := filled(); len(got) != 1 || len(got[0]) != 2 || got[0]["first_name"] != "Bo" || got[0]["street"] != street {
		t.Fatalf("filled in: %v", got)
	}

	// Not for another site, another person, a field nobody saw, or nobody.
	run(nil, "From outside", "failed") // refused, there is nobody to ask
	run(&s.adminID, "For Ada", "done")
	fake.mu.Lock()
	fake.wanted = append(fake.wanted, "phone")
	fake.mu.Unlock()
	run(&bo, "One field more", "done")
	fake.mu.Lock()
	fake.site, fake.wanted = "other.example.org", []string{"street"}
	fake.mu.Unlock()
	run(&bo, "Another site", "done")
	if got := filled(); len(got) != 0 {
		t.Fatalf("filled in without consent: %v", got)
	}

	// Withdrawn is withdrawn, and nobody withdraws for somebody else.
	mine := his.expect(http.MethodGet, "/api/v1/me/details", nil, http.StatusOK)
	list := mine["consents"].([]any)
	if len(list) != 1 || mine["details"].(map[string]any)["street"] != street {
		t.Fatalf("his own view: %v", mine)
	}
	one := "/api/v1/me/details/consents/" + list[0].(map[string]any)["id"].(string)
	admin.expect(http.MethodDelete, one, nil, http.StatusNoContent)
	fake.mu.Lock()
	fake.site = "shop.example.org"
	fake.mu.Unlock()
	run(&bo, "Order glue", "done")
	if got := filled(); len(got) != 1 {
		t.Fatalf("somebody else withdrew it: %v", got)
	}
	his.expect(http.MethodDelete, one, nil, http.StatusNoContent)
	run(&bo, "Order tape", "done")
	if got := filled(); len(got) != 0 {
		t.Fatalf("filled in after the withdrawal: %v", got)
	}

	var n int
	if err := s.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM recording_events e WHERE e::text LIKE '%'||$1||'%') +
		(SELECT count(*) FROM backlog_tasks b WHERE b::text LIKE '%'||$1||'%') + (SELECT count(*) FROM conversation_messages m WHERE m::text LIKE '%'||$1||'%') +
		(SELECT count(*) FROM audit_log a WHERE a::text LIKE '%'||$1||'%') + (SELECT count(*) FROM account_details d WHERE d::text LIKE '%'||$1||'%')`,
		street).Scan(&n); err != nil || n != 0 {
		t.Errorf("the address is readable in %d rows, %v", n, err)
	}
}
