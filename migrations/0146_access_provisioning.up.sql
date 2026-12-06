-- Automatic access provisioning (#791): covey creates an agent's own
-- target-system credential when the agent is hired, and revokes it when the
-- agent is deleted.
--
-- organizations.access_provisioning is the organisation's opt-in; off by
-- default, because it lets covey create accounts in a foreign system.
-- secrets.provisioned marks a value covey created that way. It is the only
-- thing covey ever revokes: a token a person stored is never touched. A
-- rotation keeps the mark (the successor is covey's as well); a value a
-- person writes over it clears it.
ALTER TABLE organizations ADD COLUMN access_provisioning BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE secrets ADD COLUMN provisioned BOOLEAN NOT NULL DEFAULT false;
