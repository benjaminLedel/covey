UPDATE humans SET role = 'agent_owner' WHERE role = 'member';
ALTER TABLE humans DROP CONSTRAINT humans_role_check;
ALTER TABLE humans ADD CONSTRAINT humans_role_check
    CHECK (role IN ('org_admin','agent_owner','security','auditor','controlling',
                    'platform_admin'));
ALTER TABLE approvals DROP COLUMN origin;
DROP TABLE agent_break_glass;
DROP TABLE agent_grants;
ALTER TABLE agents DROP COLUMN visibility_level;
ALTER TABLE agents DROP COLUMN visibility;
ALTER TABLE organizations DROP COLUMN private_sharing;
ALTER TABLE organizations DROP COLUMN private_agent_budget_usd;
ALTER TABLE organizations DROP COLUMN private_agent_max;
ALTER TABLE organizations DROP COLUMN private_agents;
ALTER TABLE organizations DROP COLUMN access_model;
