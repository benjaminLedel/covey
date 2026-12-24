-- A personal workspace for every account (#948): an organisation with one
-- member. Everything scoped to an organisation stays scoped that way.
ALTER TABLE organizations
    ADD COLUMN personal_account_id UUID UNIQUE REFERENCES accounts(id) ON DELETE CASCADE,
    -- The person's own monthly limit; NULL: the installation's default.
    ADD COLUMN personal_limit_usd NUMERIC(12,2) CHECK (personal_limit_usd >= 0),
    -- Set once the workspace has its assistant. Deleting the assistant later
    -- does not bring it back.
    ADD COLUMN personal_ready_at TIMESTAMPTZ;

-- Where the account was last, for the next sign-in.
ALTER TABLE accounts ADD COLUMN last_org_id UUID REFERENCES organizations(id) ON DELETE SET NULL;

-- A seat with an end: the operator looking into a workspace in an emergency.
ALTER TABLE humans ADD COLUMN expires_at TIMESTAMPTZ;

-- What a workspace used of the platform's model access, one row per request,
-- counted by the server that forwards it.
CREATE TABLE workspace_model_usage (
    id                    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    org_id                UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    agent_id              UUID REFERENCES agents(id) ON DELETE SET NULL,
    model                 TEXT NOT NULL,
    input_tokens          BIGINT NOT NULL DEFAULT 0,
    output_tokens         BIGINT NOT NULL DEFAULT 0,
    cache_read_tokens     BIGINT NOT NULL DEFAULT 0,
    cache_creation_tokens BIGINT NOT NULL DEFAULT 0,
    usd                   NUMERIC(14,6) NOT NULL,
    created_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX workspace_model_usage_org ON workspace_model_usage (org_id, created_at);

-- Every look into a workspace, readable by the person it belongs to.
CREATE TABLE workspace_inspections (
    id          UUID PRIMARY KEY,
    org_id      UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    account_id  UUID REFERENCES accounts(id) ON DELETE SET NULL,
    inspector   TEXT NOT NULL,
    reason      TEXT NOT NULL CHECK (reason <> ''),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at  TIMESTAMPTZ NOT NULL
);
CREATE INDEX workspace_inspections_org ON workspace_inspections (org_id, created_at DESC);
