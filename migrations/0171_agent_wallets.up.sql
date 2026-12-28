-- What an agent may spend (#983). No row: it buys nothing. Amounts are in the
-- smallest unit of the currency.
CREATE TABLE agent_wallets (
    agent_id     UUID PRIMARY KEY REFERENCES agents(id) ON DELETE CASCADE,
    org_id       UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    currency     TEXT NOT NULL,
    per_purchase BIGINT NOT NULL CHECK (per_purchase > 0),
    per_month    BIGINT NOT NULL CHECK (per_month >= per_purchase),
    -- ask: every purchase waits for a person's yes.
    ask          BOOLEAN NOT NULL DEFAULT TRUE,
    -- merchants: the sites it may buy from; empty is any, and then ask holds.
    merchants    TEXT[] NOT NULL DEFAULT '{}',
    updated_by   UUID REFERENCES humans(id) ON DELETE SET NULL,
    updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (ask OR cardinality(merchants) > 0)
);

-- Every purchase asked for or begun. 'asked' waits for its approval, 'open'
-- has a card and no word yet how it went, 'sent' went to the merchant,
-- 'failed' never did. open and sent count against the month.
CREATE TABLE agent_purchases (
    id          UUID PRIMARY KEY,
    org_id      UUID NOT NULL REFERENCES organizations(id) ON DELETE CASCADE,
    agent_id    UUID NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    task_id     UUID REFERENCES backlog_tasks(id) ON DELETE SET NULL,
    approval_id UUID REFERENCES approvals(id) ON DELETE SET NULL,
    site        TEXT NOT NULL,
    amount      BIGINT NOT NULL CHECK (amount > 0),
    currency    TEXT NOT NULL,
    purpose     TEXT NOT NULL,
    status      TEXT NOT NULL CHECK (status IN ('asked','open','sent','failed')),
    -- The provider's name for the card and its last digits. The number itself
    -- is never stored.
    card_ref    TEXT NOT NULL DEFAULT '',
    last4       TEXT NOT NULL DEFAULT '',
    card_closed BOOLEAN NOT NULL DEFAULT FALSE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    spent_at    TIMESTAMPTZ
);
CREATE INDEX agent_purchases_agent ON agent_purchases (agent_id, created_at DESC);
CREATE UNIQUE INDEX agent_purchases_approval ON agent_purchases (approval_id) WHERE approval_id IS NOT NULL;
CREATE INDEX agent_purchases_cards ON agent_purchases (spent_at) WHERE card_ref <> '' AND NOT card_closed;
