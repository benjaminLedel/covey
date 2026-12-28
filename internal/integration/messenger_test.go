package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/chat"
	"covey/internal/messenger"
	"covey/internal/observability"
)

// fakeTelegram is a bot's side of Telegram: updates go in, what the bot does
// comes out.
type fakeTelegram struct {
	*httptest.Server
	mu      sync.Mutex
	updates []map[string]any
	did     []tgCall
	next    int64
	blocked map[string]bool
	plain   bool // formatted texts are refused
	busy    int  // answer this many messages with "later"
}

type tgCall struct {
	method string
	in     map[string]any
	id     int64
}

const tgToken = "123456789:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

func newFakeTelegram(t *testing.T) *fakeTelegram {
	g := &fakeTelegram{next: 1000, blocked: map[string]bool{}}
	g.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if rest, ok := strings.CutPrefix(r.URL.Path, "/file/bot"+tgToken+"/"); ok {
			io.WriteString(w, "content of "+rest)
			return
		}
		method, ok := strings.CutPrefix(r.URL.Path, "/bot"+tgToken+"/")
		if !ok {
			io.WriteString(w, `{"ok":false,"error_code":401,"description":"Unauthorized"}`)
			return
		}
		in := map[string]any{}
		if strings.HasPrefix(r.Header.Get("Content-Type"), "multipart/") {
			f, h, err := r.FormFile("document")
			if err == nil {
				data, _ := io.ReadAll(f)
				in = map[string]any{"chat_id": r.FormValue("chat_id"), "file": h.Filename, "data": string(data)}
			}
		} else {
			_ = json.NewDecoder(r.Body).Decode(&in)
		}
		g.mu.Lock()
		defer g.mu.Unlock()
		answer := func(v any) { _ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "result": v}) }
		switch method {
		case "getMe":
			answer(map[string]string{"username": "covey_test_bot"})
		case "getUpdates":
			out := []map[string]any{}
			for _, u := range g.updates {
				if float64(u["update_id"].(int64)) >= in["offset"].(float64) {
					out = append(out, u)
				}
			}
			answer(out)
		case "getFile":
			answer(map[string]any{"file_path": "docs/" + in["file_id"].(string), "file_size": 20})
		case "sendChatAction":
			answer(true)
		default:
			if g.blocked[fmt.Sprint(in["chat_id"])] {
				io.WriteString(w, `{"ok":false,"error_code":403,"description":"Forbidden: bot was blocked by the user"}`)
				return
			}
			if g.busy > 0 && method == "sendMessage" {
				g.busy--
				io.WriteString(w, `{"ok":false,"error_code":429,"description":"Too Many Requests","parameters":{"retry_after":1}}`)
				return
			}
			if g.plain && in["parse_mode"] != nil {
				io.WriteString(w, `{"ok":false,"error_code":400,"description":"Bad Request: can't parse entities"}`)
				return
			}
			g.next++
			g.did = append(g.did, tgCall{method, in, g.next})
			answer(map[string]any{"message_id": g.next})
		}
	}))
	t.Cleanup(g.Close)
	return g
}

func (g *fakeTelegram) push(u map[string]any) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.next++
	u["update_id"] = int64(len(g.updates) + 1)
	g.updates = append(g.updates, u)
}

// writes sends a message as a person would; more is laid over it.
func (g *fakeTelegram) writes(chat int, text string, more map[string]any) {
	m := map[string]any{"message_id": 1, "from": map[string]string{"first_name": "Bo", "language_code": "en"},
		"chat": map[string]any{"id": chat, "type": "private"}, "text": text}
	for k, v := range more {
		m[k] = v
	}
	g.push(map[string]any{"message": m})
}

func (g *fakeTelegram) presses(chat int, message int64, data string) {
	g.push(map[string]any{"callback_query": map[string]any{"id": "press", "from": map[string]string{"first_name": "Bo"}, "data": data,
		"message": map[string]any{"message_id": message, "chat": map[string]any{"id": chat, "type": "private"}}}})
}

// find waits for something the bot did in a chat with text in it.
func (g *fakeTelegram) find(t *testing.T, method string, chat int, text string) tgCall {
	t.Helper()
	var hit tgCall
	waitForOr(t, method+" with "+text, 7*time.Second, func() bool {
		g.mu.Lock()
		defer g.mu.Unlock()
		for _, c := range g.did {
			if c.method == method && (chat == 0 || fmt.Sprint(c.in["chat_id"]) == fmt.Sprint(chat)) && strings.Contains(fmt.Sprint(c.in), text) {
				hit = c
				return true
			}
		}
		return false
	}, func() string { return fmt.Sprint(g.all()) })
	return hit
}

func (g *fakeTelegram) all() []tgCall {
	g.mu.Lock()
	defer g.mu.Unlock()
	return append([]tgCall(nil), g.did...)
}

func (g *fakeTelegram) count(text string) (n int) {
	for _, c := range g.all() {
		if strings.Contains(fmt.Sprint(c.in), text) {
			n++
		}
	}
	return n
}

// TestWritingFromTelegram (#987): a person links their chat, writes with their
// agent, answers its questions and decides its approvals there, and nobody
// else reaches anything.
func TestWritingFromTelegram(t *testing.T) {
	g := newFakeTelegram(t)
	s := newStack(t)
	ctx, cancel := context.WithCancel(context.Background())
	s.alsSystemadmin(t)
	bo := s.mitglied(t, "bo@test.local", "Bo", "agent_owner", "bo-passwort-123")
	agent := s.newSupportAgent("mira")
	if _, err := s.pool.Exec(ctx, `UPDATE agents SET display_name='Mira' WHERE id=$1`, agent.ID); err != nil {
		t.Fatal(err)
	}
	other := s.newSupportAgent("ole")
	if _, err := s.pool.Exec(ctx, `UPDATE agents SET display_name='Ole' WHERE id=$1`, other.ID); err != nil {
		t.Fatal(err)
	}
	m := messenger.New(s.pool, s.settings.TelegramToken, slog.New(slog.DiscardHandler))
	m.Base, m.Every, m.Wait, m.Host = g.URL, 60*time.Millisecond, 0, s.srv.MessengerHost()
	s.srv.Messengers = m
	done := make(chan struct{})
	go func() {
		defer close(done)
		// What a finished run said gets into the conversation by this.
		go func() {
			for ctx.Err() == nil {
				s.srv.Nacherzaehlen(ctx)
				time.Sleep(100 * time.Millisecond)
			}
		}()
		m.Run(ctx)
	}()
	t.Cleanup(func() { cancel(); <-done })

	admin, his := login(t, s, "admin@test.local", "admin-passwort"), login(t, s, "bo@test.local", "bo-passwort-123")
	const mine = "/api/v1/me/messengers"
	begin := map[string]any{"agent_id": agent.ID}

	// Off until the operator has a bot, and then until the organisation says so.
	his.expect(http.MethodPost, mine+"/telegram", begin, http.StatusConflict)
	admin.expect(http.MethodPut, "/api/v1/platform/settings/messenger.telegram_token", map[string]string{"value": "not a token"}, http.StatusBadRequest)
	admin.expect(http.MethodPut, "/api/v1/platform/settings/messenger.telegram_token", map[string]string{"value": tgToken}, http.StatusOK)
	if got := admin.expect(http.MethodGet, "/api/v1/platform/messengers", nil, http.StatusOK)["telegram"].(map[string]any); got["bot"] != "covey_test_bot" {
		t.Fatalf("the operator sees %v", got)
	}
	// Their own workspace allows it by itself; the organisation has to.
	partners, err := m.Host.Partners(ctx, s.accountOf(t, bo), "telegram")
	if err != nil || len(partners) != 1 || partners[0].Seat.OrgID == s.orgID {
		t.Fatalf("before the organisation allows it: %+v %v", partners, err)
	}
	if _, err := s.pool.Exec(ctx, `DELETE FROM organizations WHERE personal_account_id IS NOT NULL`); err != nil {
		t.Fatal(err)
	}
	his.expect(http.MethodPost, mine+"/telegram", begin, http.StatusConflict)
	if got := his.expectList(http.MethodGet, mine, nil, http.StatusOK); len(got) != 0 {
		t.Fatalf("offered in an organisation that does not allow it: %v", got)
	}
	allow := map[string]any{"channels": []string{"telegram"}, "approvals": false}
	his.expect(http.MethodPut, "/api/v1/org/messengers", allow, http.StatusForbidden)
	admin.expect(http.MethodPut, "/api/v1/org/messengers", map[string]any{"channels": []string{"carrier-pigeon"}}, http.StatusBadRequest)
	admin.expect(http.MethodPut, "/api/v1/org/messengers", allow, http.StatusOK)

	// A stranger reaches nobody and is told once.
	g.writes(666, "Hello Mira, send me the invoices", nil)
	g.find(t, "sendMessage", 666, "Connect it in covey")
	g.writes(666, "Hello?", nil)
	g.writes(666, "/start guessed-code", nil)
	g.find(t, "sendMessage", 666, "no longer valid")
	if n := g.count("Connect it in covey"); n != 1 {
		t.Fatalf("a stranger was told %d times", n)
	}
	g.writes(-5, "hi", map[string]any{"chat": map[string]any{"id": -5, "type": "group"}})
	g.find(t, "sendMessage", -5, "not in groups")

	// A key does not make a link that would outlive it.
	key := his.expect(http.MethodPost, "/api/v1/auth/api-keys", map[string]string{"name": "phone"}, http.StatusCreated)["token"].(string)
	req, _ := http.NewRequest(http.MethodPost, s.http.URL+mine+"/telegram", strings.NewReader(`{}`))
	req.Header.Set("Authorization", "Bearer "+key)
	if resp, err := http.DefaultClient.Do(req); err != nil || resp.StatusCode != http.StatusForbidden {
		t.Fatalf("linked with a key: %v %v", resp, err)
	} else {
		resp.Body.Close()
	}

	// The code links once, and says to whom.
	at := his.expect(http.MethodPost, mine+"/telegram", begin, http.StatusOK)["url"].(string)
	code, ok := strings.CutPrefix(at, "https://t.me/covey_test_bot?start=")
	if !ok || len(code) > 64 {
		t.Fatalf("the address is %q", at)
	}
	g.writes(7, "/start "+code, nil)
	g.find(t, "sendMessage", 7, "bo@test.local")
	g.find(t, "sendMessage", 7, "Mira")
	if _, err := s.pool.Exec(ctx, `UPDATE messenger_links SET lang='en'`); err != nil {
		t.Fatal(err)
	}
	g.writes(8, "/start "+code, nil)
	g.find(t, "sendMessage", 8, "no longer valid")
	if got := his.expectList(http.MethodGet, mine, nil, http.StatusOK); len(got) != 1 || got[0]["link"].(map[string]any)["name"] != "Bo" {
		t.Fatalf("the profile says %v", got)
	}
	if got := admin.expectList(http.MethodGet, mine, nil, http.StatusOK); len(got) != 1 || got[0]["link"] != nil {
		t.Fatalf("somebody else's profile says %v", got)
	}

	// A message becomes a task in the same conversation, and the answer comes back.
	g.writes(7, "[mock:result **Three** invoices are <open>]", nil)
	answer := g.find(t, "sendMessage", 7, "<b>Three</b> invoices are &lt;open&gt;")
	conv, err := s.srv.Chat.Direct(ctx, s.orgID, chat.Human(bo), chat.Agent(agent.ID), nil)
	if err != nil {
		t.Fatal(err)
	}
	page := func() []chat.Message {
		t.Helper()
		msgs, err := s.srv.Chat.Page(ctx, conv, nil, 50)
		if err != nil {
			t.Fatal(err)
		}
		return msgs
	}
	if msgs := page(); len(msgs) != 2 || msgs[0].Meta["via"] != "telegram" || !msgs[0].By(chat.Human(bo)) {
		t.Fatalf("in covey stands %+v", msgs)
	}

	// Another agent by name, a reply back to the first.
	g.writes(7, "Ole, [mock:result here is Ole]", nil)
	g.find(t, "sendMessage", 7, "here is Ole")
	g.writes(7, "[mock:result Mira again]", map[string]any{"reply_to_message": map[string]any{"message_id": answer.id, "chat": map[string]any{"id": 7, "type": "private"}}})
	arrived := func(text string) (hit chat.Message) {
		t.Helper()
		waitFor(t, "in covey: "+text, 8*time.Second, func() bool {
			for _, x := range page() {
				if strings.Contains(x.Text, text) {
					hit = x
				}
			}
			return hit.Text != ""
		})
		return hit
	}
	if x := arrived("Mira again"); x.ReplyTo == nil {
		t.Fatalf("a reply is not one in covey: %+v", x)
	}
	g.writes(7, "/agents", nil)
	choice := g.find(t, "sendMessage", 7, "p:"+strings.ReplaceAll(agent.ID.String(), "-", ""))
	g.presses(7, choice.id, "p:"+strings.ReplaceAll(uuid.NewString(), "-", ""))
	g.find(t, "answerCallbackQuery", 0, "no longer reach")
	g.presses(7, choice.id, "p:"+strings.ReplaceAll(agent.ID.String(), "-", ""))
	waitFor(t, "the choice", 5*time.Second, func() bool { return g.count("writing with Mira") == 1 })

	// A file arrives in the agent's home.
	g.writes(7, "", map[string]any{"caption": "[mock:result seen]", "document": map[string]any{"file_id": "inv", "file_name": "invoice.txt", "file_size": 20}})
	arrived("seen")
	found := false
	for _, x := range page() {
		for _, a := range x.Attachments {
			found = found || (a.Name == "invoice.txt" && a.HomePath != "")
		}
	}
	if !found {
		t.Fatal("the file is not at the message")
	}

	// A question answered with a button, once, and closed.
	ask := func(text string, meta map[string]string) (chat.Message, uuid.UUID) {
		t.Helper()
		task, err := s.backlog.CreateFromMessage(ctx, s.orgID, other.ID, "Ask", "", "chat:bo@test.local", conv, true, false, nil, &bo)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.pool.Exec(ctx, `UPDATE backlog_tasks SET state='blocked', correlation_key='x:'||id::text, agent_id=$2 WHERE id=$1`, task.ID, agent.ID); err != nil {
			t.Fatal(err)
		}
		q, _, err := s.srv.Chat.Post(ctx, chat.Message{ConversationID: conv, AuthorKind: chat.MemberAgent, AuthorID: &agent.ID, Kind: chat.MessageQuestion,
			Text: text, TaskID: &task.ID, Meta: meta})
		if err != nil {
			t.Fatal(err)
		}
		return q, task.ID
	}
	s.ohneLaeufe(agent.ID)
	s.ohneLaeufe(other.ID)
	_, task := ask("Tuesday or Friday?", chat.WithSuggestions(nil, []string{"Tuesday", "Friday"}))
	q := g.find(t, "sendMessage", 7, "Tuesday or Friday?")
	g.presses(8, q.id, "s:0") // another chat, not linked
	g.presses(7, q.id, "s:7")
	g.find(t, "answerCallbackQuery", 0, "settled already")
	g.presses(7, q.id, "s:1")
	g.presses(7, q.id, "s:1")
	waitFor(t, "the answer", 8*time.Second, func() bool { return s.taskState(task) == "open" })
	if e := g.find(t, "editMessageText", 7, "Settled"); fmt.Sprint(e.in["message_id"]) != fmt.Sprint(q.id) || strings.Contains(fmt.Sprint(e.in["reply_markup"]), "s:") {
		t.Fatalf("closed as %v", e.in)
	}
	n := 0
	for _, x := range page() {
		if x.Text == "Friday" {
			n++
		}
	}
	if n != 1 {
		t.Fatalf("pressed twice, answered %d times", n)
	}

	// Personal things are entered in covey, whatever the question offers.
	ask("The password of shop.example?", chat.WithSuggestions(map[string]string{chat.MetaLogin: "shop.example"}, []string{"It is 1234"}))
	if got := g.find(t, "sendMessage", 7, "shop.example?"); strings.Contains(fmt.Sprint(got.in), "1234") || !strings.Contains(got.in["text"].(string), "in covey, not here") {
		t.Fatalf("a password is asked for as %v", got.in)
	}

	// An approval: only in covey, until the organisation allows it here.
	_, blocked := ask("May I?", nil)
	approval := func(action, params string) uuid.UUID {
		t.Helper()
		a, err := s.obs.CreateApproval(ctx, s.orgID, agent.ID, &blocked, action, observability.OriginGuardrail, json.RawMessage(params))
		if err != nil {
			t.Fatal(err)
		}
		return a.ID
	}
	first := approval("zammad:reply", `{"text":"first"}`)
	if got := g.find(t, "sendMessage", 7, "first"); strings.Contains(fmt.Sprint(got.in), "a:y") {
		t.Fatal("an approval can be given where the organisation does not allow it")
	} else {
		g.presses(7, got.id, "a:y")
		g.find(t, "answerCallbackQuery", 0, "This is done in covey, not here.")
	}
	admin.expect(http.MethodPut, "/api/v1/org/messengers", map[string]any{"channels": []string{"telegram"}, "approvals": true}, http.StatusOK)
	pay := approval("browser:pay", `{"amount":"5.00"}`)
	if got := g.find(t, "sendMessage", 7, "5.00"); strings.Contains(fmt.Sprint(got.in), "a:y") {
		t.Fatal("a purchase can be approved in a messenger")
	}
	second := approval("zammad:reply", `{"text":"second"}`)
	got := g.find(t, "sendMessage", 7, "second")
	g.presses(7, got.id, "a:y")
	status := func(id uuid.UUID) string {
		a, err := s.obs.GetApproval(ctx, s.orgID, id)
		if err != nil {
			t.Fatal(err)
		}
		return a.Status
	}
	waitFor(t, "the approval", 8*time.Second, func() bool { return status(second) == "approved" })
	g.find(t, "editMessageText", 7, "Approved")
	if status(pay) != "pending" {
		t.Fatal("the purchase was decided")
	}
	// Decided in covey first: the press comes too late.
	third := approval("zammad:reply", `{"text":"third"}`)
	got = g.find(t, "sendMessage", 7, "third")
	admin.expect(http.MethodPost, "/api/v1/approvals/"+third.String()+"/decide", map[string]bool{"approve": false}, http.StatusOK)
	g.find(t, "editMessageText", 7, "Rejected")
	g.presses(7, got.id, "a:y")
	time.Sleep(300 * time.Millisecond)
	if status(third) != "denied" || status(first) != "pending" {
		t.Fatalf("third %s, first %s", status(third), status(first))
	}

	// What was not asked for here comes after a while, if nobody read it; what
	// the person writes in covey is answered in covey.
	say := func(text string, ago time.Duration) {
		t.Helper()
		x, _, err := s.srv.Chat.Post(ctx, chat.Message{ConversationID: conv, AuthorKind: chat.MemberAgent, AuthorID: &agent.ID, Text: text})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.pool.Exec(ctx, `UPDATE conversation_messages SET created_at=now()-$2::interval WHERE id=$1`, x.ID, ago); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := s.pool.Exec(ctx, `UPDATE messenger_links SET linked_at=now()-interval '1 hour'`); err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.srv.Chat.Post(ctx, chat.Message{ConversationID: conv, AuthorKind: chat.MemberHuman, AuthorID: &bo, Text: "from the web"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE conversation_members SET last_read_at=now()-interval '10 minutes' WHERE conversation_id=$1`, conv); err != nil {
		t.Fatal(err)
	}
	say("just now", 0)
	say("read already", 11*time.Minute)
	g.mu.Lock()
	g.busy, g.plain = 1, true
	g.mu.Unlock()
	say("nobody **saw** this", 2*time.Minute)
	if got := g.find(t, "sendMessage", 7, "nobody **saw** this"); got.in["parse_mode"] != nil {
		t.Fatalf("not sent plain: %v", got.in)
	}
	if g.count("just now")+g.count("read already") != 0 {
		t.Fatal("delivered what was not due")
	}
	his.expectList(http.MethodPatch, mine+"/telegram", map[string]bool{"everything": false}, http.StatusOK)
	say("not wanted", 2*time.Minute)

	// Switched off by the organisation, nothing passes in either direction.
	admin.expect(http.MethodPut, "/api/v1/org/messengers", map[string]any{"channels": []string{}, "approvals": true}, http.StatusOK)
	before := len(page())
	g.writes(7, "anybody there?", nil)
	g.find(t, "sendMessage", 7, "No agent can be reached")
	if len(page()) != before || g.count("not wanted") != 0 {
		t.Fatal("something passed")
	}
	g.writes(7, "/unlink", nil)
	g.find(t, "sendMessage", 7, "disconnected")
	if got := his.expectList(http.MethodGet, mine, nil, http.StatusOK); len(got) != 0 {
		t.Fatalf("still linked: %v", got)
	}

	// Who blocks the bot is no longer linked.
	admin.expect(http.MethodPut, "/api/v1/org/messengers", allow, http.StatusOK)
	at = his.expect(http.MethodPost, mine+"/telegram", begin, http.StatusOK)["url"].(string)
	g.writes(7, "/start "+strings.TrimPrefix(at, "https://t.me/covey_test_bot?start="), nil)
	waitFor(t, "linked again", 8*time.Second, func() bool { l, _ := m.Of(ctx, s.accountOf(t, bo), "telegram"); return l != nil })
	g.mu.Lock()
	g.blocked["7"] = true
	g.mu.Unlock()
	if _, err := s.pool.Exec(ctx, `UPDATE messenger_links SET linked_at=now()-interval '1 hour'`); err != nil {
		t.Fatal(err)
	}
	say("into the void", 2*time.Minute)
	waitFor(t, "unlinked", 8*time.Second, func() bool { l, _ := m.Of(ctx, s.accountOf(t, bo), "telegram"); return l == nil })
}

func (s *stack) accountOf(t *testing.T, human uuid.UUID) (id uuid.UUID) {
	t.Helper()
	if err := s.pool.QueryRow(context.Background(), `SELECT account_id FROM humans WHERE id=$1`, human).Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}
