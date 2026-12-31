-- How much an agent decides by itself (#1060): ask, '' (the platform's
-- default: ask when in doubt), decide or carry. The words are
-- agents.IndependenceLevels.
ALTER TABLE agents ADD COLUMN independence TEXT NOT NULL DEFAULT ''
    CHECK (independence IN ('ask', '', 'decide', 'carry'));
