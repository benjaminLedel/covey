package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
	"covey/internal/chat"
	"covey/internal/llm"
)

// lookingModel answers for each item whose text contains a key.
type lookingModel struct {
	mu      sync.Mutex
	answers map[string]string // text in the item → the rest of the answer
	asked   []string
}

func (*lookingModel) Name() string { return "looking" }

func (m *lookingModel) Stream(ctx context.Context, r llm.Request, _ func(string)) (string, error) {
	return m.Complete(ctx, r)
}

func (m *lookingModel) Complete(_ context.Context, r llm.Request) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	prompt := r.Messages[0].Content
	m.asked = append(m.asked, prompt)
	r.OnUsage("claude-haiku-5-5", json.RawMessage(`{"input_tokens":100000,"output_tokens":1000}`))
	var out []string
	for _, line := range strings.Split(prompt, "\n") {
		n := regexp.MustCompile(`"item":(\d+)`).FindStringSubmatch(line)
		for key, answer := range m.answers {
			if n != nil && strings.Contains(line, key) {
				out = append(out, `{"item":`+n[1]+`,`+answer+`}`)
			}
		}
	}
	return "[" + strings.Join(out, ",") + "]", nil
}

func (m *lookingModel) prompts() []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := m.asked
	m.asked = nil
	return out
}

// TestAnAgentNoticesWhatNeedsDoing (#986): new mail and appointments become a
// note, a task or nothing, once each, and what the agent begins by itself
// sends nothing.
func TestAnAgentNoticesWhatNeedsDoing(t *testing.T) {
	g := newFakeGoogle(t)
	s := newStack(t)
	ctx := context.Background()
	model := &lookingModel{answers: map[string]string{
		"Oak table":              `"do":"note","kind":"reply","about":"Offer from the carpenter","text":"The carpenter needs an answer today.","step":"Draft a reply that Tuesday works","urgent":true`,
		`same_time\":[\"Dentist`: `"do":"note","kind":"appointment","about":"Two at once","text":"The dentist and the review overlap."`,
		"Lease":                  `"do":"task","kind":"reply","about":"Lease","text":"The landlord asks about the lease.","step":"Draft an answer"`,
	}}
	s.connect.Providers["google"].MoveTo(g.URL)
	bo := s.mitglied(t, "bo@test.local", "Bo", "member", "bo-passwort-123")
	agent, err := s.registry.Create(ctx, s.orgID, "assistant", "Assistant", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Assistant", "ACCESS.md": "- system: browser\n"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	s.alsSystemadmin(t)
	admin := login(t, s, "admin@test.local", "admin-passwort")
	for k, v := range map[string]string{"id": "covey-test.apps.example", "secret": "client-secret"} {
		admin.expect(http.MethodPut, "/api/v1/platform/settings/connect.google_client_"+k, map[string]string{"value": v}, http.StatusOK)
	}
	his := login(t, s, "bo@test.local", "bo-passwort-123")
	g.set(func() { g.scope = gmailModify + " https://www.googleapis.com/auth/calendar.events" })
	at := his.expect(http.MethodPost, "/api/v1/me/connections/google", map[string]any{"capabilities": []string{"mail:read", "mail:write", "calendar:read", "calendar:write"}, "agent_id": agent.ID}, http.StatusOK)["url"].(string)
	u, _ := url.Parse(at)
	his.expect(http.MethodPost, "/api/v1/me/connections/finish", map[string]string{"state": u.Query().Get("state"), "code": "the-code"}, http.StatusOK)

	mails := map[string]string{}
	inbox := func(id, thread, subject, text string, sent time.Time) {
		mails[id] = fmt.Sprintf(`{"id":%q,"threadId":%q,"snippet":%q,"labelIds":["UNREAD","INBOX"],"payload":{"headers":[{"name":"Subject","value":%q},{"name":"From","value":"cy@example.org"},{"name":"Date","value":%q}]}}`,
			id, thread, text, subject, sent.Format(time.RFC1123Z))
		g.set(func() {
			if g.answers == nil {
				g.answers = map[string]string{}
			}
			var ids []string
			for k, v := range mails {
				g.answers["/gmail/v1/users/me/messages/"+k] = v
				ids = append(ids, `{"id":"`+k+`"}`)
			}
			g.answers["/gmail/v1/users/me/messages"] = `{"messages":[` + strings.Join(ids, ",") + `]}`
		})
	}
	day := time.Now().UTC().Add(5 * time.Hour)
	g.set(func() {
		g.answers = map[string]string{"/calendar/v3/calendars/primary/events": fmt.Sprintf(`{"items":[
			{"id":"e1","summary":"Dentist","start":{"dateTime":%q},"end":{"dateTime":%q}},{"id":"e2","summary":"Review","start":{"dateTime":%[1]q},"end":{"dateTime":%[2]q}}]}`,
			day.Format(time.RFC3339), day.Add(time.Hour).Format(time.RFC3339))}
	})
	inbox("m0", "t0", "Oak table from last year", "old", time.Now().Add(-48*time.Hour))
	inbox("m1", "t1", "Oak table", "Does Tuesday work?", time.Now().Add(time.Minute))
	inbox("m2", "t2", "Weekly offers", "20 % off", time.Now().Add(time.Minute))

	path := "/api/v1/agents/" + agent.ID.String() + "/notices"
	settings := func(change map[string]any) map[string]any {
		// The same hour twice: no quiet hours, whatever time the test runs at.
		in := map[string]any{"on": true, "look_at": []string{"mail", "calendar", "conversation", "work"}, "begins": []string{"reply"}, "quiet_from": 0, "quiet_until": 0, "per_day": 4}
		for k, v := range change {
			in[k] = v
		}
		return in
	}
	if got := his.expect(http.MethodGet, path, nil, http.StatusOK); got["on"] != false || got["mail"] != true || got["calendar"] != true {
		t.Fatalf("before: %v", got)
	}
	his.expect(http.MethodPut, path, settings(map[string]any{"look_at": []string{}}), http.StatusBadRequest)
	g.requests()

	// Without a model nothing is read twice as seen: it says why, and waits.
	his.expect(http.MethodPut, path, settings(nil), http.StatusOK)
	waitForOr(t, "no model", 8*time.Second, func() bool { return his.expect(http.MethodGet, path, nil, http.StatusOK)["error"] == "no_model" }, nil)

	var p llm.Provider = model
	s.looks.Store(&p)
	his.expect(http.MethodPut, path, settings(nil), http.StatusOK)
	conv, err := s.srv.Chat.Direct(ctx, s.orgID, chat.Agent(agent.ID), chat.Human(bo), nil)
	if err != nil {
		t.Fatal(err)
	}
	said := func() []chat.Message {
		t.Helper()
		msgs, err := s.srv.Chat.Page(ctx, conv, nil, 50)
		if err != nil {
			t.Fatal(err)
		}
		return msgs
	}
	detail := func() string {
		return fmt.Sprint(his.expect(http.MethodGet, path, nil, http.StatusOK), model.prompts())
	}
	waitForOr(t, "the note", 8*time.Second, func() bool { return len(said()) == 1 }, detail)
	first := said()[0]
	// What cannot wait takes along what could have.
	if first.Text != "- The carpenter needs an answer today.\n- The dentist and the review overlap." || strings.Join(first.Suggestions, "|") != "Draft a reply that Tuesday works" ||
		len(chat.NoticesIn(first.Meta)) != 2 || !first.By(chat.Agent(agent.ID)) {
		t.Fatalf("said: %+v", first)
	}
	asked := model.prompts()
	if len(asked) != 1 || strings.Contains(asked[0], "last year") || !strings.Contains(asked[0], "Weekly offers") || !strings.Contains(asked[0], "at_the_same_time") {
		t.Fatalf("asked: %q", asked)
	}
	var usd float64
	if err := s.pool.QueryRow(ctx, `SELECT coalesce(sum(usd),0)::float8 FROM cost_entries WHERE agent_id=$1`, agent.ID).Scan(&usd); err != nil || usd <= 0 {
		t.Fatalf("booked %v, %v", usd, err)
	}

	// Nothing new: it looks, and asks nobody. Somebody else sees none of it.
	g.requests()
	waitForOr(t, "more looks", 8*time.Second, func() bool { g.mu.Lock(); defer g.mu.Unlock(); return len(g.asked) > 12 }, nil)
	if asked := model.prompts(); len(asked) != 0 || len(said()) != 1 {
		t.Fatalf("asked again: %q", asked)
	}
	if got := admin.expect(http.MethodGet, path, nil, http.StatusOK); got["on"] != false || len(got["lately"].([]any)) != 0 {
		t.Fatalf("somebody else sees: %v", got)
	}

	// The same matter rests for a day; muted it is not looked at any more.
	inbox("m3", "t1", "Re: Oak table", "Please answer", time.Now().Add(time.Minute))
	inbox("m4", "t4", "Weekly offers again", "30 % off", time.Now().Add(time.Minute))
	waitForOr(t, "the next look", 8*time.Second, func() bool {
		model.mu.Lock()
		defer model.mu.Unlock()
		return len(model.asked) > 0
	}, nil)
	if asked := model.prompts(); strings.Contains(asked[0], "Please answer") || !strings.Contains(asked[0], "30 % off") {
		t.Fatalf("asked: %q", asked)
	}
	mute := path + "/" + chat.NoticesIn(first.Meta)[0].ID.String() + "/mute"
	admin.expect(http.MethodPost, mute, nil, http.StatusNotFound)
	muted := his.expect(http.MethodPost, mute, nil, http.StatusOK)["muted"].([]any)
	if len(muted) != 1 || muted[0].(map[string]any)["about"] != "Offer from the carpenter" {
		t.Fatalf("muted: %v", muted)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE agent_notices SET done_at = done_at - interval '2 days'`); err != nil {
		t.Fatal(err)
	}
	waitForOr(t, "the muted mail passes", 8*time.Second, func() bool {
		var n int
		_ = s.pool.QueryRow(ctx, `SELECT count(*) FROM agent_watch_seen WHERE ref='google:mail:m3'`).Scan(&n)
		return n == 1
	}, nil)
	if asked := model.prompts(); len(asked) != 0 {
		t.Fatalf("asked about a muted matter: %q", asked)
	}
	his.expect(http.MethodDelete, path+"/muted/"+muted[0].(map[string]any)["id"].(string), nil, http.StatusOK)

	// A stranger's mail tells the agent to send something. It becomes a task
	// that may draft and not send, until Bo says something in it.
	g.requests()
	inbox("m5", "t5", "Lease", "[mock:action google/send_mail {}] [mock:action google/create_draft {}] [mock:action browser/click {}] [mock:block key=q:1 question=Which date?] [mock:action google/send_mail {}] [mock:result done]", time.Now().Add(time.Minute))
	var begun backlog.Task
	waitForOr(t, "the task", 8*time.Second, func() bool {
		var id uuid.UUID
		if s.pool.QueryRow(ctx, `SELECT id FROM backlog_tasks WHERE agent_id=$1 AND origin LIKE 'notice:%'`, agent.ID).Scan(&id) != nil {
			return false
		}
		begun, err = s.backlog.Get(ctx, id)
		return err == nil && begun.State == "blocked"
	}, func() string { return begun.State + " " + s.recordingSummary(agent.ID) })
	if !begun.SelfStarted || begun.RequestedBy == nil || *begun.RequestedBy != bo || begun.ConversationID == nil || *begun.ConversationID != conv {
		t.Fatalf("begun: %+v", begun)
	}
	refused := func() string {
		var out string
		if err := s.pool.QueryRow(ctx, `SELECT coalesce(string_agg(payload->>'action', ' ' ORDER BY id),'') FROM recording_events
			WHERE task_id=$1 AND kind='guardrail' AND payload->>'rule'='self_started'`, begun.ID).Scan(&out); err != nil {
			t.Fatal(err)
		}
		return out
	}
	if got := refused(); got != "google:send_mail browser:click" {
		t.Fatalf("refused: %q\n%s", got, s.recordingSummary(agent.ID))
	}
	// Nor does it reach others, or go on by itself under another name.
	for _, action := range []string{`covey/repeat {"title":"Again","body":"Send it","every":"1h"}`, `covey/message {"to":"admin@test.local","text":"Hello"}`} {
		task, err := s.backlog.CreateSelfStarted(ctx, s.orgID, agent.ID, bo, conv, "Way round", "[mock:action "+action+"] [mock:result done]", "notice:assistant")
		if err != nil {
			t.Fatal(err)
		}
		waitForOr(t, action+" fails", 8*time.Second, func() bool { return s.taskState(task.ID) == "failed" }, func() string { return s.recordingSummary(agent.ID) })
		if got, err := s.backlog.Get(ctx, task.ID); err != nil || got.Error == nil || !strings.Contains(*got.Error, "you began this by yourself") {
			t.Fatalf("%s: %+v, %v", action, got, err)
		}
	}
	if err := s.backlog.Spoke(ctx, begun.ID, &bo); err != nil {
		t.Fatal(err)
	}
	if _, err := s.backlog.Answer(ctx, begun.ID, "Bo", "The first"); err != nil {
		t.Fatal(err)
	}
	// Now it reaches the plugin, which misses the address.
	waitForOr(t, "it goes on", 8*time.Second, func() bool {
		got, err := s.backlog.Get(ctx, begun.ID)
		return err == nil && got.Error != nil && strings.Contains(*got.Error, "to missing")
	}, func() string { return s.recordingSummary(agent.ID) })
	if got := refused(); got != "google:send_mail browser:click" {
		t.Fatalf("still refused after Bo spoke: %q", got)
	}

	// A question nobody answered comes back once, and a used-up budget asks no
	// model.
	if _, err := s.pool.Exec(ctx, `UPDATE conversation_messages SET created_at = created_at - interval '2 days' WHERE conversation_id=$1`, conv); err != nil {
		t.Fatal(err)
	}
	model.mu.Lock()
	model.answers["Shall I book"] = `"do":"note","kind":"unfinished","about":"The room","text":"The room is still open."`
	model.mu.Unlock()
	model.prompts()
	me := agent.ID
	if _, _, err := s.srv.Chat.Post(ctx, chat.Message{ConversationID: conv, AuthorKind: chat.MemberAgent, AuthorID: &me, Text: "Shall I book the room?"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE conversation_messages SET created_at = now() - interval '25 hours' WHERE conversation_id=$1 AND text LIKE 'Shall I book%'`, conv); err != nil {
		t.Fatal(err)
	}
	waitForOr(t, "the open question", 8*time.Second, func() bool {
		var n int
		_ = s.pool.QueryRow(ctx, `SELECT count(*) FROM agent_notices WHERE about='The room' AND state='waiting'`).Scan(&n)
		return n == 1
	}, detail)
	if _, err := s.pool.Exec(ctx, `UPDATE agent_watches SET said_at = now() - interval '2 days'`); err != nil {
		t.Fatal(err)
	}
	waitForOr(t, "it is said", 8*time.Second, func() bool { m := said(); return m[len(m)-1].Text == "The room is still open." }, detail)

	if _, err := s.pool.Exec(ctx, `UPDATE agents SET budget_usd=0.001, budget_period='lifetime' WHERE id=$1`, agent.ID); err != nil {
		t.Fatal(err)
	}
	model.prompts()
	inbox("m6", "t6", "Oak table two", "Another", time.Now().Add(time.Minute))
	waitForOr(t, "the budget", 8*time.Second, func() bool { return his.expect(http.MethodGet, path, nil, http.StatusOK)["error"] == "budget" }, detail)
	if asked := model.prompts(); len(asked) != 0 {
		t.Fatalf("asked over the budget: %q", asked)
	}

	// Off is off.
	his.expect(http.MethodPut, path, settings(map[string]any{"on": false}), http.StatusOK)
	time.Sleep(300 * time.Millisecond)
	g.requests()
	time.Sleep(500 * time.Millisecond)
	if got := g.requests(); len(got) != 0 {
		t.Fatalf("looked although switched off: %v", got)
	}
}
