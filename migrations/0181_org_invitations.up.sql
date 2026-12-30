-- Invitations into an organisation (#1026): an administrator names an address
-- and a role, the person accepts, and only then is there a seat.
--
-- Only the hash of the token is stored, as with account_tokens. The clear text
-- exists once, in the mail.
CREATE TABLE org_invitations (
    id          UUID PRIMARY KEY,
    org_id      UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    email       TEXT NOT NULL, -- always stored lowercase
    role        TEXT NOT NULL,
    token_hash  TEXT NOT NULL UNIQUE,
    invited_by  UUID REFERENCES humans(id) ON DELETE SET NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at  TIMESTAMPTZ NOT NULL
);

-- One open invitation per address and organisation: inviting again replaces
-- it. An accepted, declined or withdrawn one is deleted; the audit log keeps
-- who did what.
CREATE UNIQUE INDEX org_invitations_address_idx ON org_invitations (org_id, email);
CREATE INDEX org_invitations_email_idx ON org_invitations (email);
