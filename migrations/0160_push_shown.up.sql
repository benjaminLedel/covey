-- Notifications go once they are settled elsewhere (#930).

-- Whether the app on a device understands the silent message that takes
-- notifications back. An older Android build would show it as an empty one.
ALTER TABLE push_devices ADD COLUMN withdraws boolean NOT NULL DEFAULT false;

-- What stands on a person's devices: one row per person and entry announced
-- to them, until it is read, decided, or thirty days old.
CREATE TABLE push_shown (
    human_id        uuid NOT NULL REFERENCES humans(id) ON DELETE CASCADE,
    -- The entry, as push_sent names it.
    key             text NOT NULL,
    -- msg | approval | item | workflow: where to look whether it is settled.
    source          text NOT NULL,
    conversation_id uuid REFERENCES conversations(id) ON DELETE CASCADE,
    -- The approval, the open point or the workflow run.
    subject_id      uuid,
    step            text NOT NULL DEFAULT '',
    entry_at        timestamptz NOT NULL,
    at              timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (human_id, key)
);
