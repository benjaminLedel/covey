-- A person's own details, for an agent to fill into forms on their behalf
-- (#962). They belong to the login, not to an organisation, and are sealed
-- with the master key.
CREATE TABLE account_details (
    account_id UUID PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    nonce      BYTEA NOT NULL,
    ciphertext BYTEA NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- What the person agreed to: this agent, on this site, these details. With a
-- task it holds for that piece of work alone, without one until withdrawn.
-- asked is what the page wanted, fields what of it may be used: the difference
-- was seen and left out, so it is not asked for again.
CREATE TABLE detail_consents (
    id         UUID PRIMARY KEY,
    account_id UUID NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    agent_id   UUID NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    task_id    UUID REFERENCES backlog_tasks(id) ON DELETE CASCADE,
    site       TEXT NOT NULL,
    asked      TEXT[] NOT NULL,
    fields     TEXT[] NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX detail_consents_one ON detail_consents
    (account_id, agent_id, site, COALESCE(task_id, '00000000-0000-0000-0000-000000000000'::uuid));
CREATE INDEX detail_consents_agent ON detail_consents (agent_id);
CREATE INDEX detail_consents_task ON detail_consents (task_id) WHERE task_id IS NOT NULL;
