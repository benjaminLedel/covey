-- A person's own computer as a place for their agents (#885).
--
-- owner_id on a runner makes it personal: it carries only agents its owner put
-- there and is responsible for, and is no candidate for anybody else's. NULL is
-- every runner there has been so far, the organisation's.
ALTER TABLE runners ADD COLUMN owner_id UUID REFERENCES humans(id) ON DELETE CASCADE;
CREATE INDEX idx_runners_owner ON runners (owner_id) WHERE owner_id IS NOT NULL;

-- The computer an agent works on. Set, it is the only place the agent starts:
-- what it works with lies there and nowhere else. A computer that is taken off
-- leaves its agents to the organisation's runners again.
ALTER TABLE agents ADD COLUMN host_runner_id UUID REFERENCES runners(id) ON DELETE SET NULL;

-- Off until an administrator says otherwise: whoever runs an agent on their own
-- computer can read what its sandbox holds, the short-lived access included.
ALTER TABLE organizations ADD COLUMN personal_computers BOOLEAN NOT NULL DEFAULT false;
