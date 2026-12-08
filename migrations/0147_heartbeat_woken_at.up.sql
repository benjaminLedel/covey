-- Heartbeats: when a gated heartbeat last actually woke its agent.
--
-- A gated heartbeat (nur-wenn:) wakes only on a CHANGE of the work backlog.
-- That spares the agent from re-reading a state it left alone on purpose, but
-- it also lets work stand still for good: an agent that waits for a colleague,
-- who waits for it in turn, sees the same backlog on every tick and is never
-- woken again. woken_at lets the dispatcher wake it once more after a long
-- standstill (Orchestrator.StandstillAfter). NULL = not yet known; the clock
-- starts at the next tick.
ALTER TABLE agent_heartbeats ADD COLUMN woken_at TIMESTAMPTZ;
