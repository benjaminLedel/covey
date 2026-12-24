-- Every agent has the browser (#949). An agent that did not have it before had
-- no way to say it should go without, so none is left out.
INSERT INTO system_accesses (agent_id, system)
SELECT id, 'browser' FROM agents ON CONFLICT DO NOTHING;

-- When a workspace's assistant wrote to its person first (#950).
ALTER TABLE organizations ADD COLUMN personal_welcomed_at TIMESTAMPTZ;
-- In a workspace, a change to an agent can be proposed in its conversation;
-- the person accepts it there.
UPDATE organizations SET chat_config_proposals = true WHERE personal_account_id IS NOT NULL;
