-- The repository an organisation is connected to (#982, spec/02): where it
-- lies, how it is read, and what was applied from it last. The token is sealed
-- and never leaves through the API.
CREATE TABLE org_repository (
    org_id         UUID PRIMARY KEY REFERENCES organizations(id) ON DELETE CASCADE,
    provider       TEXT NOT NULL CHECK (provider IN ('github', 'gitlab')),
    url            TEXT NOT NULL,
    branch         TEXT NOT NULL,
    subdir         TEXT NOT NULL DEFAULT '',
    token_nonce    BYTEA,
    token_sealed   BYTEA,
    connected_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    applied_commit TEXT NOT NULL DEFAULT '',
    applied_at     TIMESTAMPTZ,
    applied_by     TEXT NOT NULL DEFAULT '',
    -- What the last run that did not get through said; empty after one that did.
    last_error     TEXT NOT NULL DEFAULT '',
    last_error_at  TIMESTAMPTZ
);

-- The second kind of holder of a closed configuration: not an API key but the
-- connection itself.
ALTER TABLE org_config_source ADD COLUMN connection BOOLEAN NOT NULL DEFAULT false;
