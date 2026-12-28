-- What an agent looks at by itself for one person (#986): switched on by that
-- person, for that agent.
CREATE TABLE agent_watches (
    agent_id    UUID NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    human_id    UUID NOT NULL REFERENCES humans(id) ON DELETE CASCADE,
    org_id      UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    enabled     BOOLEAN NOT NULL DEFAULT FALSE,
    -- mail, calendar, conversation, work
    look_at     TEXT[] NOT NULL DEFAULT '{}',
    -- The kinds of matter it may begin a task for without asking.
    begins      TEXT[] NOT NULL DEFAULT '{}',
    quiet_from  SMALLINT NOT NULL DEFAULT 20 CHECK (quiet_from BETWEEN 0 AND 23),
    quiet_until SMALLINT NOT NULL DEFAULT 8 CHECK (quiet_until BETWEEN 0 AND 23),
    per_day     SMALLINT NOT NULL DEFAULT 3 CHECK (per_day BETWEEN 1 AND 10),
    zone        TEXT NOT NULL DEFAULT '',
    -- Since when it looks; what is older is not news.
    since       TIMESTAMPTZ NOT NULL DEFAULT now(),
    next_look   TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- When what can wait was last said.
    said_at     TIMESTAMPTZ,
    error       TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (agent_id, human_id)
);
CREATE INDEX agent_watches_due ON agent_watches (next_look) WHERE enabled;

-- What has been looked at, so that nothing is thought about twice.
CREATE TABLE agent_watch_seen (
    agent_id UUID NOT NULL,
    human_id UUID NOT NULL,
    ref      TEXT NOT NULL,
    seen_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (agent_id, human_id, ref),
    FOREIGN KEY (agent_id, human_id) REFERENCES agent_watches(agent_id, human_id) ON DELETE CASCADE
);

-- What was worth saying or beginning.
CREATE TABLE agent_notices (
    id         UUID PRIMARY KEY,
    agent_id   UUID NOT NULL,
    human_id   UUID NOT NULL,
    -- The matter, for "say nothing more about this", and how it is called.
    matter     TEXT NOT NULL,
    about      TEXT NOT NULL,
    text       TEXT NOT NULL,
    step       TEXT NOT NULL DEFAULT '',
    urgent     BOOLEAN NOT NULL DEFAULT FALSE,
    -- waiting, said, begun, dropped
    state      TEXT NOT NULL DEFAULT 'waiting' CHECK (state IN ('waiting','said','begun','dropped')),
    message_id UUID,
    task_id    UUID REFERENCES backlog_tasks(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    done_at    TIMESTAMPTZ,
    FOREIGN KEY (agent_id, human_id) REFERENCES agent_watches(agent_id, human_id) ON DELETE CASCADE
);
CREATE INDEX agent_notices_of ON agent_notices (agent_id, human_id, created_at DESC);

-- What the person does not want to hear about any more.
CREATE TABLE agent_notice_mutes (
    id         UUID PRIMARY KEY,
    agent_id   UUID NOT NULL,
    human_id   UUID NOT NULL,
    matter     TEXT NOT NULL,
    about      TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (agent_id, human_id, matter),
    FOREIGN KEY (agent_id, human_id) REFERENCES agent_watches(agent_id, human_id) ON DELETE CASCADE
);

-- The agent began this work by itself. Until the person has said something in
-- it, nothing leaves the house.
ALTER TABLE backlog_tasks ADD COLUMN self_started BOOLEAN NOT NULL DEFAULT FALSE;
