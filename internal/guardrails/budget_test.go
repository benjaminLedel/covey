package guardrails

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"
)

func TestBudgetPeriodBounds(t *testing.T) {
	berlin, err := time.LoadLocation("Europe/Berlin")
	if err != nil {
		t.Skip("no tzdata:", err)
	}
	// Half an hour into December in Berlin is still November in UTC. The
	// month follows the clock it is given, not UTC.
	now := time.Date(2026, time.December, 1, 0, 30, 0, 0, berlin)
	if got, want := PeriodStart(BudgetMonth, now), time.Date(2026, time.December, 1, 0, 0, 0, 0, berlin); !got.Equal(want) {
		t.Errorf("start: got %v, want %v", got, want)
	}
	if got, want := PeriodEnd(BudgetMonth, now), time.Date(2027, time.January, 1, 0, 0, 0, 0, berlin); !got.Equal(want) {
		t.Errorf("end: got %v, want %v", got, want)
	}
	if got := PeriodKey(BudgetMonth, now); got != "2026-12" {
		t.Errorf("key: got %q", got)
	}
	if got := PeriodKey(BudgetMonth, now.UTC()); got != "2026-11" {
		t.Errorf("the same instant in UTC is November, got %q", got)
	}
	// December rolls over into the next year.
	dec := time.Date(2026, time.December, 15, 12, 0, 0, 0, time.UTC)
	if got, want := PeriodEnd(BudgetMonth, dec), time.Date(2027, time.January, 1, 0, 0, 0, 0, time.UTC); !got.Equal(want) {
		t.Errorf("year end: got %v, want %v", got, want)
	}
	if !PeriodStart(BudgetLifetime, now).IsZero() || !PeriodEnd(BudgetLifetime, now).IsZero() {
		t.Error("lifetime has neither a start nor an end")
	}
	if got := PeriodKey("", now); got != BudgetLifetime {
		t.Errorf("empty period is lifetime, got %q", got)
	}
}

func TestBudgetLimitPeriodValidation(t *testing.T) {
	for params, wantErr := range map[string]bool{
		`{"usd": 5}`:                       false,
		`{"usd": 5, "period": "month"}`:    false,
		`{"usd": 5, "period": "lifetime"}`: false,
		`{"usd": 5, "period": "week"}`:     true,
		`{"usd": 0, "period": "month"}`:    true,
	} {
		r := rule("global", nil, RuleBudgetLimit, "*")
		r.Params = json.RawMessage(params)
		if err := Validate(r); (err != nil) != wantErr {
			t.Errorf("%s: err=%v, wantErr=%v", params, err, wantErr)
		}
	}
}

func TestBudgetCapsKeepPeriods(t *testing.T) {
	agent := uuid.New()
	mk := func(scope string, aid *uuid.UUID, params string) Rule {
		r := rule(scope, aid, RuleBudgetLimit, "*")
		r.ID = uuid.New()
		r.Params = json.RawMessage(params)
		return r
	}
	off := mk("global", nil, `{"usd": 1}`)
	off.Enabled = false
	rules := []Rule{
		mk("global", nil, `{"usd": 400}`),
		mk("agent", &agent, `{"usd": 50, "period": "month"}`),
		mk("agent", ptr(uuid.New()), `{"usd": 2}`),
		off,
	}
	caps := BudgetCaps(rules, agent)
	if len(caps) != 2 {
		t.Fatalf("want the global lifetime cap and the agent's monthly cap, got %+v", caps)
	}
	if caps[0].USD != 400 || caps[0].Period != BudgetLifetime || caps[1].USD != 50 || caps[1].Period != BudgetMonth {
		t.Fatalf("unexpected caps %+v", caps)
	}
	if caps[1].RuleID == nil || *caps[1].RuleID != rules[1].ID {
		t.Fatalf("a cap names the rule it comes from, got %+v", caps[1])
	}
}

func ptr(id uuid.UUID) *uuid.UUID { return &id }
