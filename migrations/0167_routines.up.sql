-- What an agent repeats on its own account (#957). HEARTBEAT.md (materialised
-- in agent_heartbeats) is what people decided and reviewed; this is what the
-- agent set up itself, or a person asked it for in the chat. It is kept apart,
-- so that neither overwrites the other.
CREATE TABLE agent_routines (
    id              UUID PRIMARY KEY,
    org_id          UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    agent_id        UUID NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    -- Where its results go; NULL is nowhere, as for a heartbeat.
    conversation_id UUID REFERENCES conversations(id) ON DELETE CASCADE,
    title           TEXT NOT NULL,
    body            TEXT NOT NULL DEFAULT '',
    -- backlog.Rhythm in its written form, e.g. '2h', 'mon,thu 09:00'.
    rhythm          TEXT NOT NULL,
    -- The zone the time of day is read in: 'tz:Europe/Berlin', 'offset:60',
    -- empty for the server's.
    zone            TEXT NOT NULL DEFAULT '',
    created_by      TEXT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    next_at         TIMESTAMPTZ NOT NULL,
    last_fired_at   TIMESTAMPTZ
);
-- One of a name per conversation: a second one changes the first, and never
-- that of another conversation.
CREATE UNIQUE INDEX agent_routines_title ON agent_routines
    (agent_id, COALESCE(conversation_id, '00000000-0000-0000-0000-000000000000'::uuid), lower(title));
CREATE INDEX agent_routines_due ON agent_routines (next_at);
