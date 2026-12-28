package integration

import (
	"context"
	"net/http"
	"sync"
	"testing"
	"time"

	"covey/internal/chat"
	"covey/internal/push"
)

type fakeSender struct {
	mu   sync.Mutex
	sent []push.Message
	gone map[string]bool
}

func (f *fakeSender) Send(_ context.Context, m push.Message) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.gone[m.Token] {
		return push.ErrGone
	}
	f.sent = append(f.sent, m)
	return nil
}

func (f *fakeSender) take() []push.Message {
	f.mu.Lock()
	defer f.mu.Unlock()
	out := f.sent
	f.sent = nil
	return out
}

// TestAnAnswerReachesThePhone (#379): the person who wrote in a thread gets
// the agent's answer on their device, once, in their language, without the
// content unless the organisation allows it; what they have read is not
// pushed, and a device Apple no longer knows is forgotten.
func TestAnAnswerReachesThePhone(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("push-agent")
	admin := teamLogin(t, s)
	store := chat.New(s.pool)
	conv := direkt(t, s, s.adminID, agent.ID)
	sender := &fakeSender{gone: map[string]bool{}}
	n := &push.Notifier{Pool: s.pool, Sender: sender, Lag: time.Millisecond}

	admin.expect(http.MethodPost, "/api/v1/me/push/devices", map[string]any{
		"token": "tok-a", "platform": "ios", "environment": "development", "lang": "de-DE",
	}, http.StatusNoContent)
	admin.expect(http.MethodPost, "/api/v1/me/push/devices", map[string]any{
		"token": "bad/token", "platform": "ios", "environment": "development",
	}, http.StatusBadRequest)
	admin.expect(http.MethodPost, "/api/v1/me/push/devices", map[string]any{
		"token": "tok-a", "platform": "ios", "environment": "development", "sound": "../../x",
	}, http.StatusBadRequest)

	round := func() []push.Message {
		t.Helper()
		time.Sleep(20 * time.Millisecond)
		if _, err := n.Round(ctx); err != nil {
			t.Fatal(err)
		}
		return sender.take()
	}
	round() // the cursor starts at the migration; move it past the setup

	if _, err := sagt(ctx, store, conv, chat.Human(s.adminID), "Wie weit bist du?"); err != nil {
		t.Fatal(err)
	}
	if _, err := sagt(ctx, store, conv, chat.Agent(agent.ID), "## Stand\nDie Rechnung ist geprüft."); err != nil {
		t.Fatal(err)
	}
	got := round()
	// FCM picks Apple's environment itself: a device is production (#431).
	if len(got) != 1 || got[0].Token != "tok-a" || got[0].Environment != "production" {
		t.Fatalf("one notification to the person who wrote: %+v", got)
	}
	if got[0].Sound != "covey-bot-answer.caf" {
		t.Fatalf("the bot's answer is the default sound (#381): %q", got[0].Sound)
	}
	if got[0].Body != "" || got[0].Title == "" || got[0].AgentID != agent.ID.String() || got[0].Badge != 1 {
		t.Fatalf("without preview no content, in German, the badge is the unread count: %+v", got[0])
	}
	if again := round(); len(again) != 0 {
		t.Fatalf("an entry goes out once: %+v", again)
	}

	// With the preview the first line travels.
	admin.expect(http.MethodPatch, "/api/v1/org/push", map[string]any{"preview": true}, http.StatusOK)
	if _, err := sagt(ctx, store, conv, chat.Agent(agent.ID), "**Erledigt:** Beleg abgelegt."); err != nil {
		t.Fatal(err)
	}
	admin.expect(http.MethodPost, "/api/v1/me/push/devices", map[string]any{
		"token": "tok-a", "platform": "ios", "environment": "development", "lang": "de", "sound": "glas",
	}, http.StatusNoContent)
	got = round()
	if len(got) != 1 || got[0].Body != "Erledigt: Beleg abgelegt." {
		t.Fatalf("with preview the first line is the body: %+v", got)
	}
	if got[0].Sound != "covey-glas-answer.caf" {
		t.Fatalf("the chosen family: %q", got[0].Sound)
	}

	// Read first, then nothing is pushed.
	m, err := sagt(ctx, store, conv, chat.Agent(agent.ID), "Noch etwas.")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := store.MarkRead(ctx, conv, adminID(t, s), m.CreatedAt); err != nil {
		t.Fatal(err)
	}
	if got := round(); len(got) != 0 {
		t.Fatalf("what was read is not pushed: %+v", got)
	}

	// A device Apple no longer knows is forgotten.
	sender.gone["tok-a"] = true
	if _, err := sagt(ctx, store, conv, chat.Agent(agent.ID), "Und noch."); err != nil {
		t.Fatal(err)
	}
	round()
	var left int
	_ = s.pool.QueryRow(ctx, `SELECT count(*) FROM push_devices WHERE token='tok-a'`).Scan(&left)
	if left != 0 {
		t.Fatal("a gone token stays registered")
	}
}

func adminID(t *testing.T, s *stack) (id [16]byte) {
	t.Helper()
	if err := s.pool.QueryRow(context.Background(), `SELECT id FROM humans WHERE email='admin@test.local' ORDER BY created_at LIMIT 1`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}

// TestAToldResultIsWhatThePhoneSays (#411): with the triage on, a chat task's
// result is told in the chat before it is pushed — the notification waits for
// the sentence and carries it, not the report. Since #440 that is simply the
// order of things: the report is a message in the conversation, written once
// it is told.
func TestAToldResultIsWhatThePhoneSays(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("push-erzaehler")
	admin := teamLogin(t, s)
	sender := &fakeSender{gone: map[string]bool{}}
	n := &push.Notifier{Pool: s.pool, Sender: sender, Lag: time.Millisecond}
	admin.expect(http.MethodPatch, "/api/v1/org/chat-triage", map[string]any{"mode": "on"}, http.StatusOK)
	admin.expect(http.MethodPatch, "/api/v1/org/push", map[string]any{"preview": true}, http.StatusOK)
	admin.expect(http.MethodPost, "/api/v1/me/push/devices", map[string]any{
		"token": "tok-b", "platform": "ios", "environment": "development", "lang": "de",
	}, http.StatusNoContent)
	round := func() []push.Message {
		t.Helper()
		time.Sleep(20 * time.Millisecond)
		if _, err := n.Round(ctx); err != nil {
			t.Fatal(err)
		}
		return sender.take()
	}
	round()

	conv := direkt(t, s, s.adminID, agent.ID)
	task, err := s.backlog.CreateIn(ctx, s.orgID, agent.ID, "Rechnung prüfen", "", "chat:admin@test.local", 0, &conv)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state='done', result='## Ergebnis\n- doppelt gebucht' WHERE id=$1`, task.ID); err != nil {
		t.Fatal(err)
	}
	if got := round(); len(got) != 0 {
		t.Fatalf("the report went out before it was told: %+v", got)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET said='Die Rechnung war doppelt gebucht.', said_at=now() WHERE id=$1`, task.ID); err != nil {
		t.Fatal(err)
	}
	s.srv.Nacherzaehlen(ctx)
	got := round()
	if len(got) != 1 || got[0].Body != "Die Rechnung war doppelt gebucht." {
		t.Fatalf("the notification carries the sentence: %+v", got)
	}
}

// TestAMessengerInsteadOfThePhone (#987): who last wrote from a messenger that
// is linked and allowed gets the answer there and no push beside it.
func TestAMessengerInsteadOfThePhone(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	agent := s.newSupportAgent("push-messenger")
	admin := teamLogin(t, s)
	store := chat.New(s.pool)
	conv := direkt(t, s, s.adminID, agent.ID)
	sender := &fakeSender{gone: map[string]bool{}}
	n := &push.Notifier{Pool: s.pool, Sender: sender, Lag: time.Millisecond}
	admin.expect(http.MethodPost, "/api/v1/me/push/devices", map[string]any{
		"token": "tok-a", "platform": "ios", "environment": "development", "lang": "en",
	}, http.StatusNoContent)
	pushed := func(via string) int {
		t.Helper()
		if _, _, err := store.Post(ctx, chat.Message{ConversationID: conv, AuthorKind: chat.MemberHuman, AuthorID: &s.adminID, Text: "And?",
			Meta: map[string]string{chat.ViaMeta: via}}); err != nil {
			t.Fatal(err)
		}
		if _, _, err := store.Post(ctx, chat.Message{ConversationID: conv, AuthorKind: chat.MemberAgent, AuthorID: &agent.ID, Text: "Done."}); err != nil {
			t.Fatal(err)
		}
		time.Sleep(20 * time.Millisecond)
		if _, err := n.Round(ctx); err != nil {
			t.Fatal(err)
		}
		return len(sender.take())
	}
	if got := pushed("telegram"); got != 1 {
		t.Fatalf("written from a messenger that is no longer linked: %d pushes", got)
	}
	if _, err := s.pool.Exec(ctx, `INSERT INTO messenger_links (channel, account_id, chat_id) SELECT 'telegram', account_id, '7' FROM humans WHERE id=$1`, s.adminID); err != nil {
		t.Fatal(err)
	}
	if got := pushed("telegram"); got != 1 {
		t.Fatalf("the organisation does not allow it: %d pushes", got)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE organizations SET messengers='{telegram}' WHERE id=$1`, s.orgID); err != nil {
		t.Fatal(err)
	}
	if got := pushed("telegram"); got != 0 {
		t.Fatalf("answered there, and %d pushes", got)
	}
	if got := pushed("app"); got != 1 {
		t.Fatalf("written from the app: %d pushes", got)
	}
}
