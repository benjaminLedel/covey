-- New organisations let the agent decide between an answer and a task (#908).
-- Existing ones keep their setting: 'off' cannot tell a switch left alone
-- from one turned off.
ALTER TABLE organizations ALTER COLUMN chat_triage SET DEFAULT 'on';
