-- Sign in with Apple and Google (#1017).
--
-- Which identity at a public provider signs in as which account: provider and
-- subject, not the e-mail address, which a person may change there.
-- account_identities (0138) stays what it is: the identities an organisation's
-- own provider vouches for. These speak for no organisation.
CREATE TABLE account_signins (
    provider       TEXT NOT NULL,
    subject        TEXT NOT NULL,
    account_id     UUID NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    email          TEXT NOT NULL,  -- as the provider last named it, to show
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_login_at  TIMESTAMPTZ,
    PRIMARY KEY (provider, subject),
    UNIQUE (account_id, provider)
);
