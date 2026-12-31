-- Why a gated heartbeat is paused: its nur-wenn: condition cannot be asked
-- because the agent has no access to the system. Empty = not paused. Kept so
-- that a person is told once and the heartbeat view can say it (#1044).
ALTER TABLE agent_heartbeats ADD COLUMN no_access TEXT NOT NULL DEFAULT '';
