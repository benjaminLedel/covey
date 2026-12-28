-- The mail address of an agent (#984). The password or app registration is a
-- secret of the agent like any other; this is what covey has to know to look
-- for new mail and to say how it goes.
CREATE TABLE agent_mailboxes (
    agent_id   UUID PRIMARY KEY REFERENCES agents(id) ON DELETE CASCADE,
    org_id     UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    address    TEXT NOT NULL,
    -- The target system the agent works with: email (IMAP/SMTP) or m365.
    system     TEXT NOT NULL CHECK (system IN ('email','m365')),
    -- automatic: covey created the account and switches it off again.
    automatic  BOOLEAN NOT NULL DEFAULT FALSE,
    -- wake: whose mail becomes a task. known is the members of the
    -- organisation, where the server vouches for the sender, and answers to
    -- the agent's own mail.
    wake       TEXT NOT NULL DEFAULT 'known' CHECK (wake IN ('known','all','off')),
    -- cursor is the plugin's, opaque here.
    cursor     TEXT NOT NULL DEFAULT '',
    looked_at  TIMESTAMPTZ,
    -- The last look that worked, and what the last one failed with.
    seen_at    TIMESTAMPTZ,
    error      TEXT NOT NULL DEFAULT '',
    created_by UUID REFERENCES humans(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX agent_mailboxes_address ON agent_mailboxes (org_id, address);

-- Every address covey ever created. It outlives the agent: mail to somebody
-- who has left must not reach whoever comes after.
CREATE TABLE mail_addresses (
    address    TEXT PRIMARY KEY,
    agent_id   UUID NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- What came in and has not been told to a waiting task yet: a mail can be
-- faster than the agent that parks its task to wait for it. Kept for a day.
CREATE TABLE mail_arrivals (
    id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    agent_id   UUID NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    message_id TEXT NOT NULL,
    sender     TEXT NOT NULL,
    subject    TEXT NOT NULL,
    verified   BOOLEAN NOT NULL,
    -- task: it became a task, which counts against the hourly limit.
    task       BOOLEAN NOT NULL DEFAULT FALSE,
    told       BOOLEAN NOT NULL DEFAULT FALSE,
    at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (agent_id, message_id)
);
CREATE INDEX mail_arrivals_at ON mail_arrivals (at);
