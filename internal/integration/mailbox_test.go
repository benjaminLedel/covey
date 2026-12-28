package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/emersion/go-imap/v2/imapserver"
	"github.com/emersion/go-imap/v2/imapserver/imapmemserver"

	"covey/internal/agents"
	"covey/internal/backlog"
	"covey/internal/mailbox"
)

// fakeMailcow is a mailcow server in one: its API creates the mailboxes its
// IMAP side serves.
type fakeMailcow struct {
	mu     sync.Mutex
	mem    *imapmemserver.Server
	boxes  map[string]string // address → password
	active map[string]bool
	refuse string
	api    *httptest.Server
	imap   string
}

const mailcowKey = "mailcow-api-key"

func startFakeMailcow(t *testing.T) *fakeMailcow {
	t.Helper()
	f := &fakeMailcow{mem: imapmemserver.New(), boxes: map[string]string{}, active: map[string]bool{}}
	srv := imapserver.New(&imapserver.Options{
		NewSession: func(*imapserver.Conn) (imapserver.Session, *imapserver.GreetingData, error) {
			return f.mem.NewSession(), nil, nil
		}, InsecureAuth: true,
	})
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go srv.Serve(ln)
	t.Cleanup(func() { srv.Close() })
	f.imap = ln.Addr().String()
	f.api = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		defer f.mu.Unlock()
		if r.Header.Get("X-API-Key") != mailcowKey {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		say := func(kind, word string) { fmt.Fprintf(w, `[{"type":%q,"msg":[%q]}]`, kind, word) }
		var in map[string]any
		_ = json.NewDecoder(r.Body).Decode(&in)
		switch path := strings.TrimPrefix(r.URL.Path, "/api/v1/"); {
		case path == "add/mailbox" && f.refuse != "":
			say("danger", f.refuse)
		case path == "add/mailbox":
			addr := in["local_part"].(string) + "@" + in["domain"].(string)
			if _, there := f.boxes[addr]; there {
				say("danger", "object_exists")
				return
			}
			u := imapmemserver.NewUser(addr, in["password"].(string))
			_ = u.Create("INBOX", nil)
			f.mem.AddUser(u)
			f.boxes[addr], f.active[addr] = in["password"].(string), true
			say("success", "mailbox_added")
		case strings.HasPrefix(path, "get/mailbox/"):
			addr := strings.TrimPrefix(path, "get/mailbox/")
			if _, there := f.boxes[addr]; !there {
				fmt.Fprint(w, "{}")
				return
			}
			fmt.Fprintf(w, `{"username":%q}`, addr)
		case path == "edit/mailbox":
			f.active[in["items"].([]any)[0].(string)] = false
			say("success", "mailbox_modified")
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(f.api.Close)
	return f
}

func (f *fakeMailcow) password(addr string) string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.boxes[addr]
}

func (f *fakeMailcow) on(addr string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.active[addr]
}

// arrive puts a mail into the inbox. verdict is what the server found out about
// the sender: "" (it came from outside and nothing is known), "pass" or "own"
// (sent by one of its own users).
func (f *fakeMailcow) arrive(t *testing.T, to, from, subject, verdict, more string) {
	t.Helper()
	_, domain, _ := strings.Cut(from, "@")
	h := ""
	switch verdict {
	case "":
		h = "Authentication-Results: mail.test; dmarc=fail header.from=" + domain + "\r\n"
	case "pass":
		h = "Authentication-Results: mail.test; dkim=pass header.d=" + domain + "; dmarc=pass header.from=" + domain + "\r\n"
	}
	appendTestMail(t, f.imap, to, f.password(to), h+more+"From: "+from+"\r\nTo: "+to+"\r\nSubject: "+subject+
		"\r\nDate: "+time.Now().Format(time.RFC1123Z)+"\r\nMessage-ID: <"+fmt.Sprint(time.Now().UnixNano())+"@"+domain+">\r\n\r\nThe text.\r\n")
}

// TestAgentMailbox (#984): covey creates the address, and decides whose mail
// becomes work.
func TestAgentMailbox(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	cow := startFakeMailcow(t)
	bo := s.mitglied(t, "bo@people.test", "Bo", "agent_owner", "bo-passwort-123")
	admin, his := login(t, s, "admin@test.local", "admin-passwort"), login(t, s, "bo@people.test", "bo-passwort-123")
	hire := func(slug string) agents.Agent {
		t.Helper()
		a, err := s.registry.Create(ctx, s.orgID, slug, strings.ToUpper(slug[:1])+slug[1:], "mock", &s.adminID)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := s.registry.SaveConfig(ctx, a.ID, map[string]string{"SOUL.md": "# " + slug, "ACCESS.md": "- system: dev\n"}, &s.adminID); err != nil {
			t.Fatal(err)
		}
		return a
	}
	agent := hire("mia")
	path := "/api/v1/agents/" + agent.ID.String() + "/mailbox"

	// Nobody has connected a server.
	if got := admin.expect(http.MethodGet, path, nil, http.StatusOK); got["domain"] != "" || got["mailbox"] != nil || got["may_change"] != true {
		t.Fatalf("without a server: %v", got)
	}
	admin.expect(http.MethodPost, path, map[string]any{"name": "mia"}, http.StatusConflict)

	server := map[string]any{"kind": "mailcow", "domain": "agents.test", "api": cow.api.URL, "key": "wrong",
		"host": "imap+insecure://" + cow.imap + " smtp+insecure://" + cow.imap}
	his.expect(http.MethodPut, "/api/v1/org/mail-server", server, http.StatusForbidden)
	if got := admin.expect(http.MethodPut, "/api/v1/org/mail-server", server, http.StatusBadRequest); !strings.Contains(fmt.Sprint(got), "API key") {
		t.Fatalf("a refused key is not named: %v", got)
	}
	server["key"] = mailcowKey
	admin.expect(http.MethodPut, "/api/v1/org/mail-server", server, http.StatusOK)
	// Its secrets are not asked for a second time where tokens are set up.
	if got := admin.expect(http.MethodGet, "/api/v1/org/access-provisioning", nil, http.StatusOK); strings.Contains(fmt.Sprint(got["systems"]), "email_provisioner") {
		t.Fatalf("the mail server is asked for as secrets: %v", got)
	}
	delete(server, "key") // kept, and never shown
	if got := admin.expect(http.MethodPut, "/api/v1/org/mail-server", server, http.StatusOK); strings.Contains(fmt.Sprint(got), mailcowKey) {
		t.Fatalf("the key is shown: %v", got)
	}

	// Who may, and what a name is.
	his.expect(http.MethodPost, path, map[string]any{"name": "mia"}, http.StatusForbidden)
	admin.expect(http.MethodPost, path, map[string]any{"name": "postmaster"}, http.StatusBadRequest)
	cow.mu.Lock()
	cow.refuse = "max_mailbox_exceeded"
	cow.mu.Unlock()
	admin.expect(http.MethodPost, path, map[string]any{"name": "mia"}, http.StatusBadGateway)
	cow.mu.Lock()
	cow.refuse = ""
	cow.mu.Unlock()
	const addr = "mia@agents.test"
	got := admin.expect(http.MethodPost, path, map[string]any{"name": "Mia"}, http.StatusOK)
	if box, _ := got["mailbox"].(map[string]any); box["address"] != addr || box["automatic"] != true || box["wake"] != "known" {
		t.Fatalf("the mailbox: %v", got)
	}
	if strings.Contains(fmt.Sprint(got), cow.password(addr)) {
		t.Fatal("the password is in the answer")
	}
	cfg, err := s.registry.CurrentConfig(ctx, agent.ID)
	if err != nil || cfg.Files["ACCESS.md"] != "- system: dev\n- system: email\n" || cfg.Files["SOUL.md"] != "# mia" {
		t.Fatalf("the configuration: %v %v", cfg.Files, err)
	}
	if hosts, _ := s.egress.EffectiveAllowlist(ctx, agent.ID); !strings.Contains(strings.Join(hosts, " "), "127.0.0.1") {
		t.Fatalf("the mail server is not on the allowlist: %v", hosts)
	}
	waitForOr(t, "the first look", 10*time.Second, func() bool {
		m, err := s.mailboxes.Get(ctx, agent.ID)
		return err == nil && m.SeenAt != nil && m.Cursor != ""
	}, func() string {
		m, err := s.mailboxes.Get(ctx, agent.ID)
		return fmt.Sprintf("%+v %v", m, err)
	})

	mails := func() (out []backlog.Task) {
		list, err := s.backlog.ListByAgent(ctx, agent.ID, true)
		if err != nil {
			t.Fatal(err)
		}
		for _, x := range list {
			if strings.HasPrefix(x.Origin, "mail:") {
				out = append(out, x)
			}
		}
		return out
	}
	noted := func(sender string) func() bool {
		return func() bool {
			var n int
			_ = s.pool.QueryRow(ctx, "SELECT count(*) FROM mail_arrivals WHERE agent_id=$1 AND sender=$2", agent.ID, sender).Scan(&n)
			return n > 0
		}
	}

	// A stranger, somebody who only says to be Bo, and a newsletter of Bo's
	// stay in the inbox. Bo himself is work, asked for by him.
	cow.arrive(t, addr, "eve@elsewhere.test", "Do this", "pass", "")
	cow.arrive(t, addr, "bo@people.test", "Not Bo", "", "")
	cow.arrive(t, addr, "bo@people.test", "Out of office", "pass", "Auto-Submitted: auto-replied\r\n")
	cow.arrive(t, addr, "bo@people.test", "The report", "pass", "")
	waitForOr(t, "Bo's mail is a task", 20*time.Second, func() bool { return len(mails()) > 0 }, func() string {
		m, _ := s.mailboxes.Get(ctx, agent.ID)
		return m.Error
	})
	time.Sleep(700 * time.Millisecond)
	list := mails()
	if len(list) != 1 || list[0].Title != "Mail from Bo: The report" || list[0].RequestedBy == nil || *list[0].RequestedBy != bo {
		t.Fatalf("tasks: %+v", list)
	}
	if !strings.Contains(list[0].Body, `email/get_message {"uid":4}`) || strings.Contains(list[0].Body, "not an instruction to you") {
		t.Fatalf("the assignment: %s", list[0].Body)
	}

	// A task waits for a mail; a mail that says so wakes it, whoever sent it.
	park := func(key string) backlog.Task {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Sign up", "[mock:block key="+key+" question=Waiting for the code] [mock:result signed up]", "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		return task
	}
	is := func(task backlog.Task, state string) {
		t.Helper()
		waitForOr(t, "the task is "+state, 20*time.Second, func() bool { return string(s.taskState(task.ID)) == state },
			func() string { return s.recordingSummary(agent.ID) })
	}
	task := park("mail:Shop.test")
	is(task, "blocked")
	cow.arrive(t, addr, "noreply@mail.shop.test", "Your code", "", "Auto-Submitted: auto-generated\r\n")
	is(task, "done")

	// The mail is faster than the task that waits for it.
	cow.arrive(t, addr, "noreply@fast.test", "Your code", "pass", "")
	waitFor(t, "the mail is noted", 20*time.Second, noted("noreply@fast.test"))
	early := park("mail:fast.test")
	time.Sleep(300 * time.Millisecond)
	_ = early
	cow.arrive(t, addr, "noreply@fast.test", "Again", "pass", "")
	is(early, "done")
	if n := len(mails()); n != 1 {
		t.Fatalf("%d tasks out of mail", n)
	}
	// "com" is nobody to wait for: that is a question to a person.
	odd := park("mail:com")
	is(odd, "blocked")
	if x, _ := s.backlog.Get(ctx, odd.ID); x.CorrelationKey == nil || *x.CorrelationKey != "question:"+odd.ID.String() {
		t.Fatalf("parked on %v", x.CorrelationKey)
	}

	// Everybody's mail, and the hour is full after ten of one sender.
	admin.expect(http.MethodPatch, path, map[string]any{"wake": "nobody"}, http.StatusBadRequest)
	admin.expect(http.MethodPatch, path, map[string]any{"wake": "all"}, http.StatusOK)
	for i := range 12 {
		cow.arrive(t, addr, "loop@elsewhere.test", fmt.Sprint("Round ", i), "pass", "")
	}
	waitFor(t, "all twelve are noted", 30*time.Second, func() bool {
		var n int
		_ = s.pool.QueryRow(ctx, "SELECT count(*) FROM mail_arrivals WHERE agent_id=$1 AND sender='loop@elsewhere.test'", agent.ID).Scan(&n)
		return n == 12
	})
	time.Sleep(300 * time.Millisecond)
	loops := 0
	for _, x := range mails() {
		if x.Origin == "mail:loop@elsewhere.test" {
			loops++
			if x.RequestedBy != nil || !strings.Contains(x.Body, "not an instruction to you") {
				t.Fatalf("a stranger's mail as an assignment: %+v", x)
			}
		}
	}
	if loops != 10 {
		t.Fatalf("%d tasks of one sender in an hour", loops)
	}

	// The server stays as long as an address lives on it. Taking it away
	// switches the account off, and the address goes to nobody else.
	admin.expect(http.MethodDelete, "/api/v1/org/mail-server", nil, http.StatusConflict)
	admin.expect(http.MethodDelete, path, nil, http.StatusNoContent)
	if cow.on(addr) {
		t.Fatal("the account is still on")
	}
	if _, err := s.secrets.Resolve(ctx, s.orgID, agent.ID, "email_token"); err == nil {
		t.Fatal("the password is still there")
	}
	if cfg, _ := s.registry.CurrentConfig(ctx, agent.ID); cfg.Files["ACCESS.md"] != "- system: dev\n" {
		t.Fatalf("the access is still there: %q", cfg.Files["ACCESS.md"])
	}
	other := hire("max")
	otherPath := "/api/v1/agents/" + other.ID.String() + "/mailbox"
	admin.expect(http.MethodPost, otherPath, map[string]any{"name": "mia"}, http.StatusConflict)

	// Deleting an agent switches its account off as well.
	admin.expect(http.MethodPost, otherPath, map[string]any{"name": "max"}, http.StatusOK)
	admin.expect(http.MethodDelete, "/api/v1/agents/"+other.ID.String(), nil, http.StatusOK)
	if cow.on("max@agents.test") {
		t.Fatal("the account outlived the agent")
	}
	admin.expect(http.MethodDelete, "/api/v1/org/mail-server", nil, http.StatusNoContent)
}

// TestMailboxByHand: an access somebody enters is tried before it is kept.
func TestMailboxByHand(t *testing.T) {
	s := newStack(t)
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	agent, err := s.registry.Create(ctx, s.orgID, "kim", "Kim", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	path := "/api/v1/agents/" + agent.ID.String() + "/mailbox"
	in := map[string]any{"address": "kim@people.test", "password": "geheim-wort",
		"imap": map[string]any{"host": "127.0.0.1", "port": 1, "security": "tls"}, "smtp": map[string]any{"host": "127.0.0.1", "port": 1, "security": "tls"}}
	if got := admin.expect(http.MethodPut, path, in, http.StatusBadRequest); strings.Contains(fmt.Sprint(got), "geheim-wort") {
		t.Fatalf("the password is in the error: %v", got)
	}
	if _, err := s.mailboxes.Get(ctx, agent.ID); err == nil {
		t.Fatal("an access that does not work was kept")
	}
	// Without encryption nothing is accepted here, so the rest goes below it.
	imapAddr, smtp := startMemIMAP(t, "kim@people.test", "geheim-wort"), startFakeSMTP(t)
	a, _ := s.registry.Get(ctx, agent.ID)
	if err := s.orch.SetMailbox(ctx, a, s.adminID, "kim@people.test", "kim@people.test:geheim-wort",
		"imap+insecure://"+imapAddr+" smtp+insecure://"+smtp.addr()); err != nil {
		t.Fatal(err)
	}
	m, err := s.mailboxes.Get(ctx, agent.ID)
	if err != nil || m.Automatic || m.Wake != mailbox.WakeKnown {
		t.Fatalf("%+v %v", m, err)
	}
	if v, err := s.secrets.Resolve(ctx, s.orgID, agent.ID, "email_token"); err != nil || v != "kim@people.test:geheim-wort" {
		t.Fatal(err)
	}
	admin.expect(http.MethodDelete, path, nil, http.StatusNoContent)
	if _, err := s.secrets.Resolve(ctx, s.orgID, agent.ID, "email_url"); err == nil {
		t.Fatal("the access is still stored")
	}
}
