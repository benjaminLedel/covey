package integration

import (
	"context"
	"net/http"
	"testing"
	"time"

	"covey/internal/chat"
	"covey/internal/push"
)

// TestASettledNotificationIsTakenBack (#930): once the conversation was read
// or answered elsewhere, or the decision made, the devices that understand it
// are told which notifications to take back — once, and no others.
func TestASettledNotificationIsTakenBack(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("withdraw-agent")
	admin := teamLogin(t, s)
	store := chat.New(s.pool)
	conv := direkt(t, s, s.adminID, agent.ID)
	sender := &fakeSender{gone: map[string]bool{}}
	n := &push.Notifier{Pool: s.pool, Sender: sender, Lag: time.Millisecond}
	register := func(token string, withdraws bool) {
		admin.expect(http.MethodPost, "/api/v1/me/push/devices", map[string]any{
			"token": token, "platform": "ios", "environment": "production", "withdraws": withdraws,
		}, http.StatusNoContent)
	}
	register("tok-new", true)
	register("tok-old", false)
	round := func() (shown, back []push.Message) {
		t.Helper()
		time.Sleep(20 * time.Millisecond)
		if _, err := n.Round(ctx); err != nil {
			t.Fatal(err)
		}
		for _, m := range sender.take() {
			if len(m.Withdraw) > 0 {
				back = append(back, m)
			} else {
				shown = append(shown, m)
			}
		}
		return shown, back
	}
	round()

	say := func(who chat.Ref, text string) chat.Message {
		t.Helper()
		m, err := sagt(ctx, store, conv, who, text)
		if err != nil {
			t.Fatal(err)
		}
		return m
	}
	first := say(chat.Agent(agent.ID), "Fertig.")
	second := say(chat.Agent(agent.ID), "Und noch etwas.")
	shown, back := round()
	if len(shown) != 4 || len(back) != 0 {
		t.Fatalf("two entries on two devices, nothing taken back: %+v %+v", shown, back)
	}

	// Read up to the first: that one goes, the second stays.
	admin.expect(http.MethodPost, "/api/v1/agents/"+agent.ID.String()+"/thread/read",
		map[string]any{"at": first.CreatedAt}, http.StatusNoContent)
	_, back = round()
	if len(back) != 1 || back[0].Token != "tok-new" || len(back[0].Withdraw) != 1 ||
		back[0].Withdraw[0] != push.NoticeID("msg:"+first.ID.String()) || back[0].Badge != 1 {
		t.Fatalf("only the read one, only to the app that understands it: %+v", back)
	}
	if _, again := round(); len(again) != 0 {
		t.Fatalf("taken back once: %+v", again)
	}

	// Answered without the marker having moved: settled too.
	say(chat.Human(s.adminID), "Danke!")
	_, back = round()
	if len(back) != 1 || back[0].Withdraw[0] != push.NoticeID("msg:"+second.ID.String()) {
		t.Fatalf("an answer settles what came before it: %+v", back)
	}

	// A decision stays while it waits, whatever is read, and goes once made.
	var approval string
	if err := s.pool.QueryRow(ctx, `INSERT INTO approvals (id, org_id, agent_id, action, status, requested_at)
		VALUES (gen_random_uuid(), $1, $2, 'mail/send', 'pending', now()) RETURNING id::text`,
		s.orgID, agent.ID).Scan(&approval); err != nil {
		t.Fatal(err)
	}
	shown, _ = round()
	if len(shown) != 2 || !shown[0].Decision || shown[0].ID != push.NoticeID("apr:"+approval) {
		t.Fatalf("the approval is announced as a decision: %+v", shown)
	}
	if _, err := store.MarkRead(ctx, conv, s.adminID, time.Now()); err != nil {
		t.Fatal(err)
	}
	if _, back = round(); len(back) != 0 {
		t.Fatalf("reading does not decide: %+v", back)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE approvals SET status='approved' WHERE id=$1::uuid`, approval); err != nil {
		t.Fatal(err)
	}
	if _, back = round(); len(back) != 1 || back[0].Withdraw[0] != push.NoticeID("apr:"+approval) {
		t.Fatalf("a decision made takes its notification back: %+v", back)
	}
}

// A repeated mark moves nothing: the event it would send has every open
// thread mark itself read again.
func TestMarkingReadTwiceIsNoNews(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("read-twice")
	store := chat.New(s.pool)
	conv := direkt(t, s, s.adminID, agent.ID)
	m, err := sagt(ctx, store, conv, chat.Agent(agent.ID), "Hallo.")
	if err != nil {
		t.Fatal(err)
	}
	for i, want := range []bool{true, false} {
		if moved, err := store.MarkRead(ctx, conv, s.adminID, m.CreatedAt); err != nil || moved != want {
			t.Fatalf("mark %d: moved %v, %v", i+1, moved, err)
		}
	}
}
