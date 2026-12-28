package integration

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/benjaminLedel/covey-plugin-sdk/target"

	"covey/internal/backlog"
	"covey/internal/daemon"
)

/* The errand of #988, from the request to the receipt: an appointment that
   suits the calendar, booked on a site where the agent has no account yet and
   paid after one approval. A real browser goes through the site; calendar,
   mail and card come from stand-ins. */

// practice is a site that gives out appointments to people with an account.
type practice struct {
	*httptest.Server
	mail func(to, code string)

	mu       sync.Mutex
	accounts map[string]string // address → password
	code     string
	booked   string
	paid     string
}

const practiceHost = "termine.example.org"

func startPractice(t *testing.T) *practice {
	p := &practice{accounts: map[string]string{}}
	page := func(w http.ResponseWriter, title, body string) {
		w.Header().Set("Content-Type", "text/html")
		_, _ = fmt.Fprintf(w, "<!doctype html><title>%s</title><h1>%[1]s</h1>%s", title, body)
	}
	who := func(r *http.Request) string {
		if c, err := r.Cookie("who"); err == nil {
			return c.Value
		}
		return ""
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, _ *http.Request) {
		page(w, "Free appointments", `<ul><li><a href="/book?at=09:00">09:00</a><li><a href="/book?at=11:30">11:30</a><li><a href="/book?at=15:00">15:00</a></ul>`)
	})
	mux.HandleFunc("GET /book", func(w http.ResponseWriter, r *http.Request) {
		if who(r) == "" {
			page(w, "Register", `<form method=post action="/register"><input type=hidden name=at value="`+url.QueryEscape(r.FormValue("at"))+`">
				<input id=name name=name placeholder="Your name"><input name=email type=email placeholder=E-mail>
				<input name=a type=password autocomplete=new-password><input name=b type=password autocomplete=new-password><button>Create account</button></form>`)
			return
		}
		p.mu.Lock()
		p.booked = r.FormValue("at")
		p.mu.Unlock()
		page(w, "Checkout", `<p>Total: 24.50 EUR</p><form method=post action="/pay">
			<input name=n autocomplete=cc-number><input name=e autocomplete=cc-exp><input name=c autocomplete=cc-csc><button id=buy>Pay</button></form>`)
	})
	mux.HandleFunc("POST /register", func(w http.ResponseWriter, r *http.Request) {
		to, a := r.PostFormValue("email"), r.PostFormValue("a")
		if to == "" || len(a) < 12 || a != r.PostFormValue("b") || r.PostFormValue("name") == "" {
			page(w, "Register", "Something is missing")
			return
		}
		p.mu.Lock()
		p.accounts[to], p.code = a, "482913"
		p.mu.Unlock()
		go p.mail(to, "482913")
		page(w, "Confirm", `<form method=post action="/confirm"><input type=hidden name=email value="`+to+`">
			<input type=hidden name=at value="`+r.PostFormValue("at")+`"><input id=code name=code><button id=ok>Confirm</button></form>`)
	})
	mux.HandleFunc("POST /confirm", func(w http.ResponseWriter, r *http.Request) {
		p.mu.Lock()
		ok := p.code != "" && r.PostFormValue("code") == p.code
		p.mu.Unlock()
		if !ok {
			page(w, "Confirm", "Wrong code")
			return
		}
		http.SetCookie(w, &http.Cookie{Name: "who", Value: "yes", Path: "/", MaxAge: 3600, Secure: true, HttpOnly: true})
		at, _ := url.QueryUnescape(r.PostFormValue("at"))
		http.Redirect(w, r, "/book?at="+url.QueryEscape(at), http.StatusSeeOther)
	})
	mux.HandleFunc("POST /pay", func(w http.ResponseWriter, r *http.Request) {
		card := strings.ReplaceAll(r.PostFormValue("n"), " ", "")
		if who(r) == "" || card != cardNumber {
			page(w, "Checkout", "Declined")
			return
		}
		p.mu.Lock()
		p.paid = card
		at := p.booked
		p.mu.Unlock()
		page(w, "Thank you", "<p>Your appointment: "+at+". Paid 24.50 EUR. Receipt R-2041</p>")
	})
	p.Server = httptest.NewTLSServer(mux)
	t.Cleanup(p.Close)
	return p
}

// errandRuntime plays the agent. It is told the errand and nothing of what the
// site, the calendar or the mail will say: it reads that and decides.
type errandRuntime struct{ start, day string }

func (errandRuntime) Name() string { return "errand" }

var (
	slotRe    = regexp.MustCompile(`\d\d:\d\d`)
	codeRe    = regexp.MustCompile(`\b\d{6}\b`)
	totalRe   = regexp.MustCompile(`Total: (\d+\.\d\d) ([A-Z]{3})`)
	receiptRe = regexp.MustCompile(`R-\d+`)
)

type parked struct{ key, why string }

func (parked) Error() string { return "parked" }

func (e errandRuntime) Run(ctx context.Context, spec daemon.RunSpec, _ func(string, json.RawMessage)) (daemon.RunResult, error) {
	port := ""
	for _, v := range spec.Env {
		if p, ok := strings.CutPrefix(v, "COVEY_ACTION_PORT="); ok {
			port = p
		}
	}
	do := func(action string, params any) (map[string]any, error) {
		raw, _ := json.Marshal(params)
		req, _ := http.NewRequestWithContext(ctx, http.MethodPost, "http://127.0.0.1:"+port+"/actions/"+action, bytes.NewReader(raw))
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			return nil, err
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		var out map[string]any
		if err := json.Unmarshal(b, &out); err != nil {
			return nil, err
		}
		switch out["status"] {
		case "ok":
			data, _ := out["data"].(map[string]any)
			return data, nil
		case "pending_approval":
			return nil, parked{out["correlation_key"].(string), "May I?"}
		}
		return nil, fmt.Errorf("%s: %s", action, b)
	}
	result, err := e.errand(do)
	res := daemon.RunResult{Status: "done", Result: result, SessionID: "errand-" + spec.TaskID}
	var wait parked
	if p, ok := err.(parked); ok {
		wait = p
		res.Status, res.CorrelationKey, res.Question = "blocked", wait.key, wait.why
	} else if err != nil {
		res.Status, res.Error = "failed", err.Error()
	}
	return res, nil
}

func (e errandRuntime) errand(do func(string, any) (map[string]any, error)) (string, error) {
	type m = map[string]any
	// Run again after a wait, it looks at the page first and goes on from there.
	was := ""
	for range 40 {
		page, err := do("browser/content", m{})
		if err != nil || page["text"] == "" || page["text"] == nil {
			if _, err := do("browser/navigate", m{"url": e.start}); err != nil {
				return "", err
			}
			if page, err = do("browser/content", m{}); err != nil {
				return "", err
			}
		}
		text := fmt.Sprint(page["text"])
		if text == was { // still on its way to the next page
			time.Sleep(250 * time.Millisecond)
			continue
		}
		was = text
		heading, _, _ := strings.Cut(strings.TrimSpace(text), "\n")
		switch heading {
		case "Free appointments":
			cal, err := do("google/list_events", m{"from": e.day + "T00:00:00Z", "until": e.day + "T23:59:00Z"})
			if err != nil {
				return "", err
			}
			raw, _ := json.Marshal(cal["events"])
			type event struct {
				Start, End struct {
					DateTime time.Time `json:"dateTime"`
				}
			}
			var busy []event
			if err := json.Unmarshal(raw, &busy); err != nil {
				return "", err
			}
			slot := ""
			for _, s := range slotRe.FindAllString(text, -1) {
				from, _ := time.Parse(time.RFC3339, e.day+"T"+s+":00Z")
				if !slices.ContainsFunc(busy, func(b event) bool {
					return from.Before(b.End.DateTime) && from.Add(30*time.Minute).After(b.Start.DateTime)
				}) {
					slot = s
					break
				}
			}
			if slot == "" {
				return "", fmt.Errorf("no appointment suits, of %q", text)
			}
			if _, err := do("browser/click", m{"selector": `a:has-text("` + slot + `")`}); err != nil {
				return "", err
			}
		case "Register":
			if _, err := do("browser/type", m{"selector": "#name", "text": "Bo"}); err != nil {
				return "", err
			}
			if _, err := do("browser/sign_up", m{}); err != nil {
				return "", err
			}
		case "Confirm":
			mail, err := do("email/wait_for", m{"from": practiceHost, "seconds": 20})
			if err != nil {
				return "", err
			}
			raw, _ := json.Marshal(mail)
			code := codeRe.FindString(regexp.MustCompile(`code is \d{6}`).FindString(string(raw)))
			if code == "" {
				return "", fmt.Errorf("no code in %s", raw)
			}
			if _, err := do("browser/type", m{"selector": "#code", "text": code}); err != nil {
				return "", err
			}
			if _, err := do("browser/click", m{"selector": "#ok"}); err != nil {
				return "", err
			}
		case "Checkout":
			sum := totalRe.FindStringSubmatch(text)
			if sum == nil {
				return "", fmt.Errorf("no total in %q", text)
			}
			if _, err := do("browser/pay", m{"amount": sum[1], "currency": sum[2], "purpose": "the appointment", "button": "#buy"}); err != nil {
				return "", err
			}
		case "Thank you":
			receipt := receiptRe.FindString(text)
			at, err := time.Parse(time.RFC3339, e.day+"T"+slotRe.FindString(text)+":00Z")
			if err != nil {
				return "", err
			}
			if _, err := do("google/create_event", m{"subject": "Appointment, " + receipt, "start": at.Format(time.RFC3339),
				"end": at.Add(30 * time.Minute).Format(time.RFC3339)}); err != nil {
				return "", err
			}
			return "Booked for " + slotRe.FindString(text) + " and paid. Receipt: " + receipt, nil
		default:
			return "", fmt.Errorf("lost on %q", text)
		}
	}
	return "", fmt.Errorf("going round in circles")
}

// TestAnErrandFromTheRequestToTheReceipt is the "done when" of #988.
func TestAnErrandFromTheRequestToTheReceipt(t *testing.T) {
	if b, _ := daemon.LiveBrowserSource(); b == nil {
		t.Skip("the browser plugin compiled in has no live view")
	} else if _, ok := b.(daemon.SignUpBrowser); !ok {
		t.Skip("the browser plugin compiled in opens no accounts")
	}
	// The browser takes the stand-in's certificate and finds it under a name.
	wrap := filepath.Join(t.TempDir(), "chrome")
	if err := os.WriteFile(wrap, []byte("#!/bin/sh\nexec '"+findChrome(t)+"' --ignore-certificate-errors --host-resolver-rules='MAP "+
		practiceHost+" 127.0.0.1' \"$@\"\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("COVEY_BROWSER_CHROME_PATH", wrap)
	// One browser per process: not that of the test before, and none for the next.
	target.Shutdown()
	t.Cleanup(target.Shutdown)

	g, cow, cards, site := newFakeGoogle(t), startFakeMailcow(t), &cardMaker{}, startPractice(t)
	const addr, day = "mia@agents.test", "2031-03-04"
	site.mail = func(to, code string) {
		appendTestMail(t, cow.imap, to, cow.password(to), "From: noreply@"+practiceHost+"\r\nTo: "+to+"\r\nSubject: Welcome\r\nDate: "+
			time.Now().Format(time.RFC1123Z)+"\r\nMessage-ID: <1@"+practiceHost+">\r\n\r\nYour code is "+code+".\r\n")
	}
	const events = "/calendar/v3/calendars/primary/events"
	g.set(func() {
		g.scope = "https://www.googleapis.com/auth/calendar.events"
		g.answers = map[string]string{events: `{"id":"e1","items":[
			{"id":"a","summary":"Dentist","start":{"dateTime":"` + day + `T08:45:00Z"},"end":{"dateTime":"` + day + `T09:20:00Z"}},
			{"id":"b","summary":"Lunch","start":{"dateTime":"` + day + `T11:00:00Z"},"end":{"dateTime":"` + day + `T13:00:00Z"}}]}`}
	})
	_, port, _ := strings.Cut(strings.TrimPrefix(site.URL, "https://"), ":")
	start := "https://" + practiceHost + ":" + port + "/"
	daemon.RegisterRuntime(daemon.RuntimeDescriptor{Name: "errand", Label: "Errand",
		Capabilities: daemon.RuntimeCapabilities{Resume: true}, New: func() daemon.Runtime { return errandRuntime{start, day} }})

	s := newStackWith(t, stackOpts{cards: cards})
	ctx := context.Background()
	s.connect.Providers["google"].MoveTo(g.URL)
	bo := s.mitglied(t, "bo@test.local", "Bo", "member", "bo-passwort-123")
	if _, err := s.pool.Exec(ctx, `UPDATE accounts SET platform_role='system_admin' WHERE email='admin@test.local'`); err != nil {
		t.Fatal(err)
	}
	admin, his := login(t, s, "admin@test.local", "admin-passwort"), login(t, s, "bo@test.local", "bo-passwort-123")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "mia", "Mia", "errand", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Mia"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	base := "/api/v1/agents/" + agent.ID.String()

	// What the errand needs: an address, a wallet, and Bo's calendar.
	admin.expect(http.MethodPut, "/api/v1/org/mail-server", map[string]any{"kind": "mailcow", "domain": "agents.test", "api": cow.api.URL, "key": mailcowKey,
		"host": "imap+insecure://" + cow.imap + " smtp+insecure://" + cow.imap}, http.StatusOK)
	admin.expect(http.MethodPost, base+"/mailbox", map[string]any{"name": "mia"}, http.StatusOK)
	admin.expect(http.MethodPut, base+"/wallet", map[string]any{"currency": "EUR", "per_purchase": 5000, "per_month": 8000}, http.StatusOK)
	admin.expect(http.MethodPut, "/api/v1/platform/settings/connect.google_client_id", map[string]string{"value": "covey-test.apps.example"}, http.StatusOK)
	admin.expect(http.MethodPut, "/api/v1/platform/settings/connect.google_client_secret", map[string]string{"value": "client-secret"}, http.StatusOK)
	u, err := url.Parse(his.expect(http.MethodPost, "/api/v1/me/connections/google",
		map[string]any{"capabilities": []string{"calendar:write"}, "agent_id": agent.ID}, http.StatusOK)["url"].(string))
	if err != nil {
		t.Fatal(err)
	}
	his.expect(http.MethodPost, "/api/v1/me/connections/finish", map[string]string{"state": u.Query().Get("state"), "code": "the-code"}, http.StatusOK)

	task, err := s.backlog.CreateBy(ctx, s.orgID, agent.ID, bo, "Book me an appointment", "On "+day+", when I am free.", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	is := func(state string) {
		t.Helper()
		waitForOr(t, "the errand is "+state, 60*time.Second, func() bool {
			st := string(s.taskState(task.ID))
			if st == "failed" && state != "failed" {
				t.Fatalf("the errand failed: %s", s.recordingSummary(agent.ID))
			}
			return st == state
		}, func() string { return s.recordingSummary(agent.ID) })
	}

	// Asked once, about the money.
	is("blocked")
	if issued, _ := cards.count(); issued != 0 || site.paid != "" {
		t.Fatal("paid without being asked")
	}
	list := admin.expectList(http.MethodGet, "/api/v1/approvals?status=pending", nil, http.StatusOK)
	if len(list) != 1 {
		t.Fatalf("one approval expected: %v", list)
	}
	if p := list[0]["params"].(map[string]any); p["amount"] != "24.50" || p["site"] != practiceHost+":"+port {
		t.Fatalf("asked about %v", p)
	}
	admin.expect(http.MethodPost, "/api/v1/approvals/"+list[0]["id"].(string)+"/decide", map[string]any{"approve": true}, http.StatusOK)
	is("done")

	// Booked where the calendar is free, paid once, entered, and reported.
	site.mu.Lock()
	password := site.accounts[addr]
	if site.booked != "15:00" || site.paid != cardNumber || len(site.accounts) != 1 {
		t.Errorf("booked %q, paid %q, accounts for %d", site.booked, site.paid, len(site.accounts))
	}
	site.mu.Unlock()
	if issued, _ := cards.count(); issued != 1 {
		t.Errorf("%d cards", issued)
	}
	g.set(func() {
		if len(g.sent) != 1 || !strings.Contains(g.sent[0], "R-2041") || !strings.Contains(g.sent[0], day+"T15:00:00Z") {
			t.Errorf("entered in the calendar: %v", g.sent)
		}
	})
	got, err := s.backlog.Get(ctx, task.ID)
	if err != nil || got.Result == nil || !strings.Contains(*got.Result, "15:00") || !strings.Contains(*got.Result, "R-2041") {
		t.Fatalf("reported: %v, %v", got.Result, err)
	}
	var questions int
	if err := s.pool.QueryRow(ctx, `SELECT count(*) FROM approvals WHERE agent_id=$1`, agent.ID).Scan(&questions); err != nil || questions != 1 {
		t.Errorf("asked %d times, %v", questions, err)
	}

	// The account is the agent's from now on, and its password is seen nowhere.
	if l := admin.expectList(http.MethodGet, base+"/logins", nil, http.StatusOK); len(l) != 1 || l[0]["own"] != true || l[0]["username"] != addr {
		t.Errorf("its logins: %v", l)
	}
	if password == "" || readable(t, s, password) != 0 {
		t.Error("the password can be read somewhere")
	}
	if readable(t, s, cardNumber) != 0 {
		t.Error("the card can be read somewhere")
	}
}

// readable counts the rows a value stands in where people or models read.
func readable(t *testing.T, s *stack, value string) (n int) {
	t.Helper()
	if err := s.pool.QueryRow(context.Background(), `SELECT (SELECT count(*) FROM recording_events e WHERE e::text LIKE '%'||$1||'%') +
		(SELECT count(*) FROM backlog_tasks b WHERE b::text LIKE '%'||$1||'%') + (SELECT count(*) FROM conversation_messages m WHERE m::text LIKE '%'||$1||'%') +
		(SELECT count(*) FROM audit_log a WHERE a::text LIKE '%'||$1||'%') + (SELECT count(*) FROM secrets c WHERE c::text LIKE '%'||$1||'%') +
		(SELECT count(*) FROM approvals a WHERE a::text LIKE '%'||$1||'%')`, value).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// signUpBrowser has a registration form open.
type signUpBrowser struct {
	fakeBrowser
	site, name string
	refuse     bool
	got        []string
}

func (b *signUpBrowser) SignUp(ctx context.Context,
	create func(ctx context.Context, site, name string) (string, string, error),
) (map[string]any, bool, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	user, password, err := create(ctx, b.site, b.name)
	if err != nil {
		return nil, false, err
	}
	b.got = append(b.got, user, password)
	return map[string]any{"title": "Hello " + password, "form_gone": !b.refuse}, true, nil
}

// TestOpeningAnAccount (#993): who may have one opened, and which password it
// gets.
func TestOpeningAnAccount(t *testing.T) {
	fake := &signUpBrowser{fakeBrowser: fakeBrowser{open: true}, site: "Shop.example.org", refuse: true}
	useBrowser(t, fake)
	s := newStack(t)
	ctx := context.Background()
	bo := s.mitglied(t, "bo@test.local", "Bo", "member", "bo-passwort-123")
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "buyer", "Buyer", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Buyer"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	const body = "[mock:action browser/sign_up {}] [mock:result opened]"
	run := func(title, state string, asked bool) (user, password string) {
		t.Helper()
		fake.mu.Lock()
		fake.got = nil
		fake.mu.Unlock()
		create := func() (backlog.Task, error) {
			return s.backlog.Create(ctx, s.orgID, agent.ID, title, body, "webhook:trigger", 3)
		}
		if asked {
			create = func() (backlog.Task, error) {
				return s.backlog.CreateBy(ctx, s.orgID, agent.ID, bo, title, body, "manual", 3)
			}
		}
		task, err := create()
		if err != nil {
			t.Fatal(err)
		}
		waitForOr(t, title+" is "+state, 20*time.Second, func() bool { return string(s.taskState(task.ID)) == state },
			func() string { return s.recordingSummary(agent.ID) })
		fake.mu.Lock()
		defer fake.mu.Unlock()
		if len(fake.got) == 2 {
			return fake.got[0], fake.got[1]
		}
		return "", ""
	}
	name := func(n string) {
		fake.mu.Lock()
		fake.name = n
		fake.mu.Unlock()
	}

	// Nobody asked for it; or there is no name for the account.
	name("ada@example.org")
	if u, _ := run("From outside", "failed", false); u != "" {
		t.Fatal("an account nobody asked for")
	}
	name("")
	if u, _ := run("Without a name", "failed", true); u != "" {
		t.Fatalf("an account for %q", u)
	}

	// The site refuses the form: the next try has the same password, and what
	// the agent corrected in the name is kept.
	name("ada@example.org")
	_, first := run("Order paper", "done", true)
	name(" bea@example.org ")
	user, second := run("Order it again", "done", true)
	if len(first) != 20 || first != second || user != "bea@example.org" {
		t.Fatalf("%d characters, the same: %t, for %q", len(first), first == second, user)
	}
	if n := readable(t, s, first); n != 0 {
		t.Errorf("the password is readable in %d rows", n)
	}
	logins := "/api/v1/agents/" + agent.ID.String() + "/logins"
	if l := admin.expectList(http.MethodGet, logins, nil, http.StatusOK); len(l) != 1 || l[0]["own"] != true || l[0]["username"] != "bea@example.org" {
		t.Errorf("the list: %v", l)
	}

	// A login a person stored stays as it is.
	admin.expect(http.MethodPut, logins, map[string]any{"site": "shop.example.org", "username": "ada", "password": "Kiebitz-4711"}, http.StatusOK)
	if u, _ := run("Once more", "failed", true); u != "" {
		t.Error("the login of a person was replaced")
	}
	if l := admin.expectList(http.MethodGet, logins, nil, http.StatusOK); len(l) != 1 || l[0]["own"] != nil || l[0]["username"] != "ada" {
		t.Errorf("the list: %v", l)
	}
	admin.expect(http.MethodDelete, logins+"?site=shop.example.org", nil, http.StatusNoContent)

	// Its own subject for the guard rails.
	admin.expect(http.MethodPost, "/api/v1/guardrails", map[string]any{"scope_level": "global", "rule_type": "deny_action", "pattern": "browser:sign_up"}, http.StatusCreated)
	if u, _ := run("Forbidden", "done", true); u != "" {
		t.Error("the guard rail did not hold")
	}
}
