-- People write with their agents from a messenger (#987).

-- Which messengers an organisation allows, and whether approvals may be given
-- there. Off unless switched on. A personal workspace allows them all: linking
-- a messenger is that person's own decision.
ALTER TABLE organizations
    ADD COLUMN messengers TEXT[] NOT NULL DEFAULT '{}',
    ADD COLUMN messenger_approvals BOOLEAN NOT NULL DEFAULT FALSE;

-- A person's account at a messenger. It belongs to the login.
CREATE TABLE messenger_links (
    channel    TEXT NOT NULL,
    account_id UUID NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    -- Where the messenger delivers to: the chat with the bot.
    chat_id    TEXT NOT NULL,
    -- What the person is called there.
    name       TEXT NOT NULL DEFAULT '',
    lang       TEXT NOT NULL DEFAULT 'en',
    zone       TEXT NOT NULL DEFAULT '',
    -- The agent a message goes to that is no reply to another one.
    agent_id   UUID REFERENCES agents(id) ON DELETE SET NULL,
    -- Also deliver what was not asked for in the messenger.
    everything BOOLEAN NOT NULL DEFAULT TRUE,
    linked_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (channel, account_id),
    UNIQUE (channel, chat_id)
);

-- A code a person takes from their profile to the messenger, good once.
CREATE TABLE messenger_codes (
    code_hash  BYTEA PRIMARY KEY,
    channel    TEXT NOT NULL,
    account_id UUID NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    agent_id   UUID REFERENCES agents(id) ON DELETE CASCADE,
    lang       TEXT NOT NULL,
    zone       TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- What was delivered into a messenger: once each, found again by a reply or a
-- button, and closed when it was settled somewhere else.
CREATE TABLE messenger_sent (
    channel     TEXT NOT NULL,
    chat_id     TEXT NOT NULL,
    kind        TEXT NOT NULL CHECK (kind IN ('message','approval')),
    subject_id  UUID NOT NULL,
    external_id TEXT NOT NULL DEFAULT '',
    -- sending: a process is at it, or died at it; then it is not repeated.
    state       TEXT NOT NULL CHECK (state IN ('sending','sent','pressed','retry','failed')),
    tries       INT NOT NULL DEFAULT 1,
    -- It carries buttons or waits for an answer.
    open        BOOLEAN NOT NULL DEFAULT FALSE,
    at          TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (channel, chat_id, kind, subject_id)
);
CREATE INDEX messenger_sent_external ON messenger_sent (channel, chat_id, external_id);
CREATE INDEX messenger_sent_open ON messenger_sent (channel) WHERE open;

-- How far a channel's updates were read.
CREATE TABLE messenger_cursor (
    channel TEXT PRIMARY KEY,
    -- Another bot counts anew.
    bot     TEXT NOT NULL,
    at      BIGINT NOT NULL,
    -- Why nothing can be read, for the operator.
    error   TEXT NOT NULL DEFAULT ''
);
