-- The last page an agent had open in its browser (#929): one picture per agent,
-- replaced by the next, so that the page is still there once the work is done.
CREATE TABLE agent_last_pages (
    agent_id  uuid PRIMARY KEY REFERENCES agents(id) ON DELETE CASCADE,
    image     bytea NOT NULL,
    page      jsonb NOT NULL,
    steps     jsonb NOT NULL DEFAULT '[]'::jsonb,
    taken_at  timestamptz NOT NULL DEFAULT now()
);
