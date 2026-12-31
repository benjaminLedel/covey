-- Since when the check behind a heartbeat's nur-wenn: has been failing, and
-- when a person was told (#1046). NULL = the last check got an answer.
ALTER TABLE agent_heartbeats ADD COLUMN check_failing_since TIMESTAMPTZ;
ALTER TABLE agent_heartbeats ADD COLUMN check_failing_told_at TIMESTAMPTZ;
