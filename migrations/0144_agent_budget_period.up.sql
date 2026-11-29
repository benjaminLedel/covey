-- Agent budgets per period (#781). budget_period says what budget_usd is
-- measured against: the agent's whole cost history (lifetime, the meaning it
-- always had) or the cost since the start of the current calendar month.
--
-- budget_paused_until marks a pause the budget set and that lifts on its own:
-- the start of the next period. NULL for every other pause — a human's kill
-- switch, the fleet stop, a lifetime cap — and any explicit kill or resume
-- clears it, so a person's decision always outranks the calendar.
--
-- budget_warned remembers the period and cap for which the 80 % notice went
-- out, so it is sent once per period and again after the cap was changed.
ALTER TABLE agents
    ADD COLUMN budget_period TEXT NOT NULL DEFAULT 'lifetime'
        CHECK (budget_period IN ('lifetime', 'month')),
    ADD COLUMN budget_paused_until TIMESTAMPTZ,
    ADD COLUMN budget_warned TEXT NOT NULL DEFAULT '';
