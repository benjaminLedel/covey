-- How much of an agent's work a person sees (#931) belongs to the account,
-- like its language: chosen once, the same in every organisation and app.
-- Empty until somebody chooses.
ALTER TABLE accounts ADD COLUMN level TEXT NOT NULL DEFAULT ''
    CHECK (level IN ('', 'simple', 'standard', 'tech'));
