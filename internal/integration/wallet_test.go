package integration

import (
	"context"
	"errors"
	"net/http"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"covey/internal/backlog"
	"covey/internal/wallet"
)

const cardNumber = "4000056655665556"

// cardMaker is a card provider that keeps what it issued and closed.
type cardMaker struct {
	mu     sync.Mutex
	orders []wallet.Order
	closed []string
	fail   error
}

func (*cardMaker) Name() string { return "test" }

func (c *cardMaker) Issue(_ context.Context, o wallet.Order) (wallet.Card, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.fail != nil {
		return wallet.Card{}, c.fail
	}
	c.orders = append(c.orders, o)
	return wallet.Card{Ref: "card-" + o.ID.String(), Number: cardNumber, Month: 3, Year: 2031, CVC: "940", Holder: "COVEY"}, nil
}

func (c *cardMaker) Close(_ context.Context, ref string) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.closed = append(c.closed, ref)
	return nil
}

func (c *cardMaker) count() (issued, closed int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.orders), len(c.closed)
}

// shopBrowser stands at a checkout.
type shopBrowser struct {
	fakeBrowser
	site string
	// broken: the form does not take the card, nothing is sent.
	broken bool
	// slow is how long the browser takes to come back after a no or a wait.
	slow  time.Duration
	cards []string
}

func (b *shopBrowser) Pay(ctx context.Context, _, _ string,
	lookup func(ctx context.Context, site string) (map[string]string, error),
) (map[string]any, bool, error) {
	b.mu.Lock()
	site, broken, slow := b.site, b.broken, b.slow
	b.mu.Unlock()
	c, err := lookup(ctx, site)
	if err != nil {
		time.Sleep(slow)
		return nil, false, err
	}
	b.mu.Lock()
	b.cards = append(b.cards, c["number"]+" "+c["month"]+"/"+c["year"])
	b.mu.Unlock()
	if broken {
		return nil, false, errors.New("the form refused " + c["number"])
	}
	return map[string]any{"title": "Thank you, 4000 0566 5566 5556"}, true, nil
}

// TestBuyingWithinLimits (#983): without a wallet nothing is bought; with one a
// person is asked, the limits hold, and the card is seen by nobody.
func TestBuyingWithinLimits(t *testing.T) {
	fake, cards := &shopBrowser{fakeBrowser: fakeBrowser{open: true}, site: "shop.example.org"}, &cardMaker{}
	useBrowser(t, fake)
	s := newStackWith(t, stackOpts{cards: cards})
	ctx := context.Background()
	s.mitglied(t, "bo@test.local", "Bo", "agent_owner", "bo-passwort-123")
	admin, his := login(t, s, "admin@test.local", "admin-passwort"), login(t, s, "bo@test.local", "bo-passwort-123")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "buyer", "Buyer", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Buyer"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	path := "/api/v1/agents/" + agent.ID.String() + "/wallet"
	buy := func(amount, purpose, state string) backlog.Task {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, purpose+" "+amount,
			`[mock:action browser/pay {"amount":"`+amount+`","currency":"EUR","purpose":"`+purpose+`","button":"#buy"}] [mock:result bought]`, "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitForOr(t, purpose+" for "+amount+" is "+state, 20*time.Second, func() bool { return string(s.taskState(task.ID)) == state },
			func() string { return s.recordingSummary(agent.ID) })
		return task
	}
	issued := func(want, closed int) {
		t.Helper()
		if i, c := cards.count(); i != want || c != closed {
			t.Fatalf("%d cards issued and %d closed, want %d and %d", i, c, want, closed)
		}
	}
	decide := func(yes bool) map[string]any {
		t.Helper()
		list := admin.expectList(http.MethodGet, "/api/v1/approvals?status=pending", nil, http.StatusOK)
		if len(list) != 1 {
			t.Fatalf("one approval expected: %v", list)
		}
		admin.expect(http.MethodPost, "/api/v1/approvals/"+list[0]["id"].(string)+"/decide", map[string]any{"approve": yes}, http.StatusOK)
		return list[0]["params"].(map[string]any)
	}
	done := func(task backlog.Task) {
		t.Helper()
		waitForOr(t, task.Title+" went on", 20*time.Second, func() bool {
			st := s.taskState(task.ID)
			return st == backlog.StateDone || st == backlog.StateFailed
		}, func() string { return s.recordingSummary(agent.ID) })
	}

	if got := admin.expect(http.MethodGet, path, nil, http.StatusOK); got["provider"] != "test" || got["wallet"] != nil || got["may_change"] != true {
		t.Fatalf("before there is a wallet: %v", got)
	}
	buy("10.00", "Paper", "failed")
	issued(0, 0)

	// Money is the administrator's to give, and not to be asked has to be said.
	his.expect(http.MethodPut, path, map[string]any{"currency": "EUR", "per_purchase": 5000, "per_month": 8000}, http.StatusForbidden)
	admin.expect(http.MethodPut, path, map[string]any{"currency": "EUR", "per_purchase": 5000, "per_month": 8000, "ask": false}, http.StatusBadRequest)
	if got := admin.expect(http.MethodPut, path, map[string]any{"currency": "EUR", "per_purchase": 5000, "per_month": 8000}, http.StatusOK); got["ask"] != true {
		t.Fatalf("a wallet that does not ask: %v", got)
	}

	// The run knows its limits and who asks (#995).
	told := func(want string) {
		t.Helper()
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "What it is told", "[mock:prompt]", "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		waitFor(t, "the prompt", 20*time.Second, func() bool { return s.taskState(task.ID) == backlog.StateDone })
		got, err := s.backlog.Get(ctx, task.ID)
		if err != nil || got.Result == nil || !strings.Contains(*got.Result, "up to 50.00 EUR on one purchase and 80.00 EUR in a calendar month") ||
			!strings.Contains(*got.Result, want) {
			t.Errorf("not told %q, %v", want, err)
		}
	}
	told("covey asks a person before every purchase")

	// Asked with what, where and how much; one yes is one purchase.
	first := buy("30.00", "Paper", "blocked")
	issued(0, 0)
	if p := decide(true); p["site"] != "shop.example.org" || p["amount"] != "30.00" || p["currency"] != "EUR" || p["purpose"] != "Paper" {
		t.Fatalf("asked about %v", p)
	}
	done(first)
	issued(1, 0)
	if o := cards.orders[0]; o.Amount != 3000 || o.Currency != "EUR" || o.Site != "shop.example.org" {
		t.Fatalf("a card for %+v", o)
	}
	refused := buy("30.00", "Paper", "blocked")
	decide(false)
	done(refused)
	issued(1, 0)

	// Above the single limit and above the rest of the month: nobody is asked.
	buy("50.01", "Chair", "failed")
	buy("50.00", "Lamp", "blocked")
	// Between the question and the yes the rest is used up by another purchase.
	admin.expect(http.MethodPut, path, map[string]any{"currency": "EUR", "per_purchase": 5000, "per_month": 6000}, http.StatusOK)
	decide(true)
	time.Sleep(300 * time.Millisecond)
	issued(1, 0)

	// Among named merchants without asking, and nowhere else.
	free := map[string]any{"currency": "EUR", "per_purchase": 5000, "per_month": 8000, "ask": false, "merchants": []string{"https://example.org/shop"}}
	admin.expect(http.MethodPut, path, free, http.StatusOK)
	told("covey does not ask anybody")
	buy("20.00", "Pens", "done")
	issued(2, 0)
	fake.mu.Lock()
	fake.site = "example.org.evil.example"
	fake.mu.Unlock()
	buy("1.00", "Pens", "failed")
	issued(2, 0)

	// Nothing sent: the card is closed, then the amount is free again.
	fake.mu.Lock()
	fake.site, fake.broken = "shop.example.org", true
	fake.mu.Unlock()
	buy("30.00", "Ink", "failed")
	waitFor(t, "the card is closed", 5*time.Second, func() bool { _, c := cards.count(); return c == 1 })
	fake.mu.Lock()
	fake.broken = false
	fake.mu.Unlock()
	cards.mu.Lock()
	cards.fail = errors.New("the provider is down")
	cards.mu.Unlock()
	buy("30.00", "Toner", "failed")
	cards.mu.Lock()
	cards.fail = nil
	cards.mu.Unlock()
	buy("30.00", "Glue", "done")
	issued(4, 1)
	buy("0.01", "A clip", "failed") // the month is full
	issued(4, 1)

	// A guard rail stands above the wallet.
	free["per_month"] = 100000
	admin.expect(http.MethodPut, path, free, http.StatusOK)
	rule := admin.expect(http.MethodPost, "/api/v1/guardrails", map[string]any{"scope_level": "global", "rule_type": "deny_action", "pattern": "browser:pay"}, http.StatusCreated)
	buy("2.00", "Tape", "failed")
	admin.expect(http.MethodDelete, "/api/v1/guardrails/"+rule["id"].(string), nil, http.StatusOK)
	admin.expect(http.MethodPost, "/api/v1/guardrails", map[string]any{"scope_level": "global", "rule_type": "require_approval", "pattern": "browser:pay"}, http.StatusCreated)
	asked := buy("2.00", "Tape", "blocked")
	issued(4, 1)
	decide(true)
	done(asked)
	issued(5, 1)

	got := admin.expect(http.MethodGet, path, nil, http.StatusOK)
	if got["used"] != float64(8200) {
		t.Errorf("used this month: %v", got["used"])
	}
	var states []string
	for _, p := range got["purchases"].([]any) {
		states = append(states, p.(map[string]any)["status"].(string))
	}
	// The latest first: tape, glue, toner, ink, pens, lamp, paper refused, paper.
	if want := []string{"sent", "sent", "failed", "failed", "sent", "approved", "refused", "sent"}; !slices.Equal(states, want) {
		t.Errorf("the statement: %v", states)
	}
	if last := got["purchases"].([]any)[0].(map[string]any); last["last4"] != "5556" || last["decided_by"] == "" {
		t.Errorf("a line of it: %v", last)
	}

	// Taken away, nothing is bought, and the statement stays.
	admin.expect(http.MethodDelete, path, nil, http.StatusNoContent)
	buy("1.00", "Pins", "failed")
	if got := admin.expect(http.MethodGet, path, nil, http.StatusOK); got["wallet"] != nil || len(got["purchases"].([]any)) != 8 {
		t.Errorf("after it was taken away: %v", got)
	}
	if n := len(fake.cards); n != 5 || fake.cards[0] != cardNumber+" 03/2031" {
		t.Errorf("the browser got %d cards", n)
	}
	var n int
	if err := s.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM recording_events e WHERE replace(e::text,' ','') LIKE '%'||$1||'%') +
		(SELECT count(*) FROM backlog_tasks b WHERE replace(b::text,' ','') LIKE '%'||$1||'%') + (SELECT count(*) FROM agent_purchases p WHERE p::text LIKE '%'||$1||'%') +
		(SELECT count(*) FROM approvals a WHERE a::text LIKE '%'||$1||'%') + (SELECT count(*) FROM audit_log a WHERE a::text LIKE '%'||$1||'%')`,
		cardNumber).Scan(&n); err != nil || n != 0 {
		t.Errorf("the card is readable in %d rows, %v", n, err)
	}
}

// TestApprovedBeforeTheRunEnded (#989): a decision given while the agent is
// still finishing its answer reaches the task once it waits.
func TestApprovedBeforeTheRunEnded(t *testing.T) {
	fake, cards := &shopBrowser{fakeBrowser: fakeBrowser{open: true}, site: "example.org", slow: time.Second}, &cardMaker{}
	useBrowser(t, fake)
	s := newStackWith(t, stackOpts{cards: cards})
	ctx := context.Background()
	admin := login(t, s, "admin@test.local", "admin-passwort")
	admin.expect(http.MethodPatch, "/api/v1/targets/browser", map[string]any{"enabled": true}, http.StatusOK)
	agent, err := s.registry.Create(ctx, s.orgID, "buyer", "Buyer", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.registry.SaveConfig(ctx, agent.ID, map[string]string{"SOUL.md": "# Buyer"}, &s.adminID); err != nil {
		t.Fatal(err)
	}
	if err := s.wallets.Put(ctx, s.orgID, agent.ID, nil, wallet.Wallet{Currency: "EUR", PerPurchase: 100, PerMonth: 1000, Ask: true, Merchants: []string{}}); err != nil {
		t.Fatal(err)
	}
	for i, yes := range []bool{true, false} {
		task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Buy", `[mock:action browser/pay {"amount":"1.00","currency":"EUR","purpose":"Pens","button":"#buy"}] [mock:result bought]`, "manual", 3)
		if err != nil {
			t.Fatal(err)
		}
		var list []map[string]any
		waitFor(t, "it asks", 20*time.Second, func() bool {
			list = admin.expectList(http.MethodGet, "/api/v1/approvals?status=pending", nil, http.StatusOK)
			return len(list) == 1
		})
		if st := s.taskState(task.ID); st != backlog.StateInProgress {
			t.Fatalf("the run was over already: %s", st)
		}
		admin.expect(http.MethodPost, "/api/v1/approvals/"+list[0]["id"].(string)+"/decide", map[string]any{"approve": yes}, http.StatusOK)
		want := map[bool]string{true: backlog.StateDone, false: backlog.StateFailed}[yes]
		waitForOr(t, "the task goes on", 20*time.Second, func() bool { return s.taskState(task.ID) == want },
			func() string { return s.recordingSummary(agent.ID) })
		if n, _ := cards.count(); n != 1 {
			t.Fatalf("round %d: %d cards", i, n)
		}
	}
}

// TestTwoPurchasesAtOnce: both fit alone, only one fits into the month.
func TestTwoPurchasesAtOnce(t *testing.T) {
	s := newStackWith(t, stackOpts{cards: &cardMaker{}})
	ctx := context.Background()
	agent, err := s.registry.Create(ctx, s.orgID, "buyer", "Buyer", "mock", &s.adminID)
	if err != nil {
		t.Fatal(err)
	}
	task, err := s.backlog.Create(ctx, s.orgID, agent.ID, "Buy", "", "manual", 3)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.wallets.Put(ctx, s.orgID, agent.ID, nil, wallet.Wallet{Currency: "EUR", PerPurchase: 100, PerMonth: 150, Merchants: []string{"example.org"}}); err != nil {
		t.Fatal(err)
	}
	errs := make([]error, 8)
	var wg sync.WaitGroup
	for i := range errs {
		wg.Go(func() {
			_, errs[i] = s.wallets.Begin(ctx, s.orgID, agent.ID, task.ID, uuid.Nil, wallet.Purchase{Site: "example.org", Amount: 100, Currency: "EUR", Purpose: "x"})
		})
	}
	wg.Wait()
	ok := 0
	for _, err := range errs {
		var no wallet.Refusal
		if err == nil {
			ok++
		} else if !errors.As(err, &no) {
			t.Error(err)
		}
	}
	if ok != 1 {
		t.Errorf("%d purchases went through", ok)
	}
	// The same again in the same work is asked about, even here.
	if err := s.wallets.Put(ctx, s.orgID, agent.ID, nil, wallet.Wallet{Currency: "EUR", PerPurchase: 100, PerMonth: 900, Merchants: []string{"example.org"}}); err != nil {
		t.Fatal(err)
	}
	for amount, want := range map[int64]bool{100: true, 99: false} {
		if ask, err := s.wallets.MustAsk(ctx, agent.ID, task.ID, wallet.Purchase{Site: "example.org", Amount: amount, Currency: "EUR"}); err != nil || ask != want {
			t.Errorf("%d again: asks %t, %v", amount, ask, err)
		}
	}
}
