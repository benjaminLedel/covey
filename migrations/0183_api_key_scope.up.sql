-- What a key is for (#1038). 'full' is what every key was until now: the rights
-- of its seat. 'handover' reaches one route, the MCP endpoint, through which a
-- developer tool gives work to agents and reads what became of it.
ALTER TABLE api_keys ADD COLUMN scope text NOT NULL DEFAULT 'full'
    CONSTRAINT api_keys_scope_known CHECK (scope IN ('full', 'handover'));
