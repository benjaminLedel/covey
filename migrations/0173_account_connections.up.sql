-- A person's own Google or Microsoft account (#985). It belongs to the login,
-- not to an organisation. The refresh token is sealed with the master key and
-- never leaves the control plane.
CREATE TABLE account_connections (
    account_id   UUID NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    provider     TEXT NOT NULL CHECK (provider IN ('google','microsoft')),
    -- The address at the provider, as the provider named it.
    email        TEXT NOT NULL,
    -- What the person allowed there, in covey's words: mail:read, files:write …
    capabilities TEXT[] NOT NULL,
    nonce        BYTEA NOT NULL,
    ciphertext   BYTEA NOT NULL,
    connected_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    used_at      TIMESTAMPTZ,
    -- The provider no longer takes the sign-in; the person has to do it again.
    ended        BOOLEAN NOT NULL DEFAULT FALSE,
    PRIMARY KEY (account_id, provider)
);

-- The agents that may use it, in work this person gave them.
CREATE TABLE account_connection_agents (
    account_id UUID NOT NULL,
    provider   TEXT NOT NULL,
    agent_id   UUID NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, provider, agent_id),
    FOREIGN KEY (account_id, provider) REFERENCES account_connections(account_id, provider) ON DELETE CASCADE
);
CREATE INDEX account_connection_agents_agent ON account_connection_agents (agent_id);

-- A sign-in that was started and has not come back. Only its own login can
-- finish it, once, within a quarter of an hour.
CREATE TABLE account_connection_attempts (
    state_hash   BYTEA PRIMARY KEY,
    account_id   UUID NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    provider     TEXT NOT NULL,
    capabilities TEXT[] NOT NULL,
    -- The agent the person was asked for; it may use the account at once.
    agent_id     UUID REFERENCES agents(id) ON DELETE CASCADE,
    nonce        BYTEA NOT NULL,
    ciphertext   BYTEA NOT NULL,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Somebody other than the person a task is for has told the agent something in
-- it. From then on it no longer reaches that person's accounts.
ALTER TABLE backlog_tasks ADD COLUMN others_spoke BOOLEAN NOT NULL DEFAULT FALSE;
