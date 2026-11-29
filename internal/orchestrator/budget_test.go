package orchestrator

import (
	"testing"
	"time"

	"covey/internal/guardrails"
)

func TestJudgeBudget(t *testing.T) {
	now := time.Date(2026, time.November, 20, 10, 0, 0, 0, time.UTC)
	december := time.Date(2026, time.December, 1, 0, 0, 0, 0, time.UTC)
	month := func(usd, spent float64) budgetCheck {
		return budgetCheck{cap: guardrails.BudgetCap{USD: usd, Period: guardrails.BudgetMonth}, spent: spent}
	}
	life := func(usd, spent float64) budgetCheck {
		return budgetCheck{cap: guardrails.BudgetCap{USD: usd, Period: guardrails.BudgetLifetime}, spent: spent}
	}

	t.Run("within every cap", func(t *testing.T) {
		v := judgeBudget([]budgetCheck{month(50, 10), life(400, 100)}, now)
		if v.exceeded != nil || v.warn != nil {
			t.Fatalf("nothing to do, got %+v", v)
		}
	})
	t.Run("monthly cap pauses until the next month", func(t *testing.T) {
		v := judgeBudget([]budgetCheck{month(50, 50), life(400, 120)}, now)
		if v.exceeded == nil || v.exceeded.cap.Period != guardrails.BudgetMonth {
			t.Fatalf("the monthly cap must pause, got %+v", v)
		}
		if v.until == nil || !v.until.Equal(december) {
			t.Fatalf("the pause lifts on the first of December, got %v", v.until)
		}
	})
	t.Run("an exceeded lifetime cap keeps the pause", func(t *testing.T) {
		v := judgeBudget([]budgetCheck{month(50, 60), life(100, 100)}, now)
		if v.exceeded == nil || v.exceeded.cap.Period != guardrails.BudgetLifetime {
			t.Fatalf("the lifetime cap is the one to report, got %+v", v)
		}
		if v.until != nil {
			t.Fatalf("a new month brings nothing back while the lifetime cap is used up, got %v", v.until)
		}
	})
	t.Run("warns past 80 percent", func(t *testing.T) {
		v := judgeBudget([]budgetCheck{month(50, 45), life(400, 330)}, now)
		if v.exceeded != nil || v.warn == nil {
			t.Fatalf("want a warning, got %+v", v)
		}
		if v.warn.cap.Period != guardrails.BudgetMonth {
			t.Fatalf("the warning names the cap closest to its limit (90%% before 82.5%%), got %+v", v.warn)
		}
	})
	t.Run("no warning once paused", func(t *testing.T) {
		v := judgeBudget([]budgetCheck{month(50, 55), life(400, 390)}, now)
		if v.exceeded == nil || v.warn != nil {
			t.Fatalf("a pause replaces the warning, got %+v", v)
		}
	})
}
