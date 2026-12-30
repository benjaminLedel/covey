-- Reporting a message and blocking a person (#1033).
--
-- A report keeps the text and the author's name as they stood: a message goes
-- with its conversation, and an agent can be renamed or deleted, while the
-- report is still to be looked at. It goes with the organisation, so a deleted
-- personal workspace takes its reports along.
CREATE TABLE content_reports (
    id              uuid PRIMARY KEY,
    org_id          uuid NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    conversation_id uuid REFERENCES conversations(id) ON DELETE SET NULL,
    -- No foreign key: the id says which message it was, also afterwards.
    message_id      uuid NOT NULL,
    author_kind     text NOT NULL CHECK (author_kind IN ('human', 'agent', 'system')),
    author_id       uuid,
    author_name     text NOT NULL DEFAULT '',
    text            text NOT NULL,
    reporter_id     uuid REFERENCES humans(id) ON DELETE SET NULL,
    reporter_name   text NOT NULL DEFAULT '',
    reason          text NOT NULL,
    note            text NOT NULL DEFAULT '',
    -- 'pending' | 'resolved'; notify drops the mail about one resolved before
    -- it went out.
    status          text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'resolved')),
    created_at      timestamptz NOT NULL DEFAULT now(),
    resolved_at     timestamptz,
    resolved_by     text NOT NULL DEFAULT ''
);
CREATE INDEX idx_content_reports_org ON content_reports(org_id, created_at DESC);
-- The same person reporting the same message again changes the report.
CREATE UNIQUE INDEX idx_content_reports_once ON content_reports(message_id, reporter_id);

-- Who does not want to hear from whom. Between seats, because a person writes
-- to another as a member of an organisation.
CREATE TABLE human_blocks (
    blocker_id uuid NOT NULL REFERENCES humans(id) ON DELETE CASCADE,
    blocked_id uuid NOT NULL REFERENCES humans(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (blocker_id, blocked_id),
    CHECK (blocker_id <> blocked_id)
);
CREATE INDEX idx_human_blocks_blocked ON human_blocks(blocked_id);
