-- More than a personal workspace has (#1000): its own number of agents, NULL
-- for the usual one, and the request its owner sent to the operator. Setting a
-- limit answers the request and clears it.
ALTER TABLE organizations
    ADD COLUMN personal_max_agents INT CHECK (personal_max_agents >= 0),
    ADD COLUMN personal_upgrade_at TIMESTAMPTZ,
    ADD COLUMN personal_upgrade_note TEXT NOT NULL DEFAULT '';
