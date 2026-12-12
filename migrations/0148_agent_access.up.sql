-- Access per agent (FR-004): who sees an agent, who gives it work, who owns it.
--
-- A seat's level for an agent is derived (internal/access): from the owner,
-- the supervisor, the agent's visibility and the grants below. The
-- organisation decides whether the derivation applies at all: access_model
-- 'open' reproduces the behaviour before this migration (every agent visible
-- to every seat, org_admin and agent_owner may change every agent), 'scoped'
-- switches the per-agent levels on. Existing organisations start open.

ALTER TABLE organizations ADD COLUMN access_model TEXT NOT NULL DEFAULT 'open'
    CHECK (access_model IN ('open', 'scoped'));
-- Who may create private agents: nobody, the agent_owner role and above, or
-- every member. Limits per person; 0 = no limit.
ALTER TABLE organizations ADD COLUMN private_agents TEXT NOT NULL DEFAULT 'nobody'
    CHECK (private_agents IN ('nobody', 'agent_owner', 'member'));
ALTER TABLE organizations ADD COLUMN private_agent_max INTEGER NOT NULL DEFAULT 3
    CHECK (private_agent_max >= 0);
ALTER TABLE organizations ADD COLUMN private_agent_budget_usd NUMERIC(12,2) NOT NULL DEFAULT 0
    CHECK (private_agent_budget_usd >= 0);
-- Who may open a private agent to its department or the whole organisation:
-- its owner, or only org_admin. Single grants stay with the owner either
-- way; a wider circle is a decision for the organisation.
ALTER TABLE organizations ADD COLUMN private_sharing TEXT NOT NULL DEFAULT 'org_admin'
    CHECK (private_sharing IN ('owner', 'org_admin'));

-- visibility_level is what visibility hands out: colleagues of the department
-- or the whole organisation get it. Existing agents are visible to the whole
-- organisation, as before; under 'scoped' that means view, not work.
ALTER TABLE agents ADD COLUMN visibility TEXT NOT NULL DEFAULT 'org'
    CHECK (visibility IN ('private', 'department', 'org'));
ALTER TABLE agents ADD COLUMN visibility_level TEXT NOT NULL DEFAULT 'view'
    CHECK (visibility_level IN ('view', 'work'));

CREATE TABLE agent_grants (
    agent_id     UUID NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    org_id       UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    subject_kind TEXT NOT NULL CHECK (subject_kind IN ('human', 'department')),
    subject_id   UUID NOT NULL,
    level        TEXT NOT NULL CHECK (level IN ('view', 'work', 'own')),
    granted_by   UUID REFERENCES humans(id) ON DELETE SET NULL,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (agent_id, subject_kind, subject_id)
);
CREATE INDEX agent_grants_org ON agent_grants (org_id);

-- Break glass: security or an auditor opens one agent for a limited time,
-- with a reason that goes into the audit trail.
CREATE TABLE agent_break_glass (
    id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id     UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    agent_id   UUID NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    human_id   UUID NOT NULL REFERENCES humans(id) ON DELETE CASCADE,
    reason     TEXT NOT NULL CHECK (length(trim(reason)) > 0),
    opened_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX agent_break_glass_active ON agent_break_glass (human_id, agent_id, expires_at);

-- Secrets need no table of their own: an org-wide secret already reaches only
-- the agents it is assigned to (secret_assignments), and only org_admin and
-- security assign. The owner of a private agent manages that agent's own
-- secrets and nothing beyond them (httpapi: rolesOnly(…, ownPrivate)).

-- Where an approval came from. A guard-rail gate (a central rule demanded the
-- yes) is decided by security and by the agent's owner, never by work alone;
-- a work gate (a workflow step, an action that always asks) by whoever may
-- give the agent work. Approvals from before are counted as guard-rail gates:
-- the stricter reading for a row whose origin nobody recorded.
ALTER TABLE approvals ADD COLUMN origin TEXT NOT NULL DEFAULT 'guardrail'
    CHECK (origin IN ('guardrail', 'work'));

-- member: a seat that uses the agents it is given.
ALTER TABLE humans DROP CONSTRAINT humans_role_check;
ALTER TABLE humans ADD CONSTRAINT humans_role_check
    CHECK (role IN ('org_admin','agent_owner','security','auditor','controlling','member',
                    'platform_admin'));
