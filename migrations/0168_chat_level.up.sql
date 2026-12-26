-- On the technical level a person can choose apart how much the conversations
-- show (#960). Empty: they follow the level.
ALTER TABLE accounts ADD COLUMN chat_level TEXT NOT NULL DEFAULT ''
    CHECK (chat_level IN ('', 'simple', 'standard', 'tech'));
