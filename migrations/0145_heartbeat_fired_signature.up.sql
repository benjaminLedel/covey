-- Heartbeats: what a run was woken for (#764).
--
-- last_work_sig is advanced after a successful run to the state the target
-- system shows then. For a plugin that signs item by item that state also
-- lists the items the run never touched — a run that stops after five of
-- twelve cases marked the other seven as handled, and nothing woke the agent
-- for them again.
--
-- To advance only the items the run worked on, the refresh needs two states
-- that stay fixed for the whole run, continuations included:
--   fired_work_sig — the signature the heartbeat fired on ('' = unknown: a
--                    manual firing or a plugin without a signature; the
--                    refresh then advances as before)
--   prior_work_sig — the watermark before that firing, i.e. what earlier runs
--                    had already handled
ALTER TABLE agent_heartbeats
    ADD COLUMN fired_work_sig TEXT NOT NULL DEFAULT '',
    ADD COLUMN prior_work_sig TEXT NOT NULL DEFAULT '';
